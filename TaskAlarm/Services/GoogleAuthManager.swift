import Foundation
import AuthenticationServices
import SafariServices
import CryptoKit
import Network
import UIKit

enum GoogleOAuthMode: String, Codable, CaseIterable {
    case loopbackDesktop = "desktop_loopback"
    case iosCustomScheme = "ios_scheme"

    var title: String {
        switch self {
        case .loopbackDesktop:
            return "ใส่ Client ID ในแอปทันที (Desktop App - ไม่ต้อง Build ใหม่)"
        case .iosCustomScheme:
            return "iOS Client ID (ฝังตอน Build บน GitHub)"
        }
    }
}

struct GoogleOAuthConfig: Codable {
    var mode: GoogleOAuthMode
    var clientID: String
    var clientSecret: String
}

struct StoredGoogleTokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userEmail: String?
}

private struct GoogleTokenExchangeResponse: Codable {
    let access_token: String
    let expires_in: Int
    let refresh_token: String?
    let token_type: String?
}

private struct GoogleUserInfoResponse: Codable {
    let email: String?
}

enum GoogleAuthError: LocalizedError {
    case missingClientID
    case invalidAuthURL
    case loopbackListenerFailed(String)
    case cancelled
    case missingAuthCode
    case tokenExchangeFailed(String)
    case notSignedIn

    var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "กรุณาใส่ Google OAuth Client ID ในหน้าตั้งค่าก่อนครับ"
        case .invalidAuthURL:
            return "สร้างลิงก์ล็อกอิน Google ไม่สำเร็จ กรุณาตรวจสอบ Client ID"
        case .loopbackListenerFailed(let msg):
            return "เปิดพอร์ตเชื่อมต่อชั่วคราวไม่สำเร็จ: \(msg)"
        case .cancelled:
            return "ยกเลิกการล็อกอิน Google"
        case .missingAuthCode:
            return "ไม่ได้รับรหัสยืนยัน (code) จาก Google"
        case .tokenExchangeFailed(let msg):
            return "แลกโทเค็น Google ไม่สำเร็จ: \(msg)"
        case .notSignedIn:
            return "ยังไม่ได้เชื่อมต่อบัญชี Google"
        }
    }
}

@MainActor
final class GoogleAuthManager: NSObject, ObservableObject {
    static let shared = GoogleAuthManager()

    private let tokensKeychainAccount = "google_oauth_tokens_v1"
    private let configKeychainAccount = "google_oauth_config_v1"

    @Published private(set) var isSignedIn: Bool = false
    @Published private(set) var connectedEmail: String?
    @Published var oauthConfig: GoogleOAuthConfig

    private var webAuthSession: ASWebAuthenticationSession?
    private var activeLoopbackListener: NWListener?
    private weak var activeSafariVC: SFSafariViewController?

    override private init() {
        let bundledClientID = (Bundle.main.object(forInfoDictionaryKey: "GOOGLE_IOS_CLIENT_ID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if let saved = KeychainHelper.readCodable(GoogleOAuthConfig.self, account: configKeychainAccount) {
            if saved.clientID.isEmpty && !bundledClientID.isEmpty {
                self.oauthConfig = GoogleOAuthConfig(mode: .iosCustomScheme, clientID: bundledClientID, clientSecret: "")
            } else {
                self.oauthConfig = saved
            }
        } else if !bundledClientID.isEmpty {
            self.oauthConfig = GoogleOAuthConfig(mode: .iosCustomScheme, clientID: bundledClientID, clientSecret: "")
        } else {
            self.oauthConfig = GoogleOAuthConfig(mode: .loopbackDesktop, clientID: "", clientSecret: "")
        }

        super.init()

        if let tokens = KeychainHelper.readCodable(StoredGoogleTokens.self, account: tokensKeychainAccount) {
            self.isSignedIn = true
            self.connectedEmail = tokens.userEmail
        }
    }

    func saveConfig(_ config: GoogleOAuthConfig) {
        let trimmed = GoogleOAuthConfig(
            mode: config.mode,
            clientID: config.clientID.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: config.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        self.oauthConfig = trimmed
        KeychainHelper.saveCodable(trimmed, account: configKeychainAccount)
    }

    func signOut() {
        KeychainHelper.delete(account: tokensKeychainAccount)
        isSignedIn = false
        connectedEmail = nil
    }

    // MARK: - Interactive Sign-In

    func signIn() async throws {
        let clientID = oauthConfig.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            throw GoogleAuthError.missingClientID
        }

        let verifier = Self.generateCodeVerifier()
        let challenge = Self.generateCodeChallenge(from: verifier)

        switch oauthConfig.mode {
        case .iosCustomScheme:
            try await signInWithIOSScheme(clientID: clientID, verifier: verifier, challenge: challenge)
        case .loopbackDesktop:
            try await signInWithLoopbackServer(
                clientID: clientID,
                clientSecret: oauthConfig.clientSecret,
                verifier: verifier,
                challenge: challenge
            )
        }
    }

    // MARK: - Mode 1: iOS Custom URL Scheme (ASWebAuthenticationSession)

    private func signInWithIOSScheme(clientID: String, verifier: String, challenge: String) async throws {
        let prefix = clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        let reverseScheme = "com.googleusercontent.apps.\(prefix)"
        let redirectURI = "\(reverseScheme):/oauthredirect"

        guard let authURL = buildGoogleAuthorizeURL(clientID: clientID, redirectURI: redirectURI, challenge: challenge) else {
            throw GoogleAuthError.invalidAuthURL
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: reverseScheme) { url, error in
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: GoogleAuthError.cancelled)
                    return
                }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url else {
                    continuation.resume(throwing: GoogleAuthError.missingAuthCode)
                    return
                }
                continuation.resume(returning: url)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.webAuthSession = session
            session.start()
        }
        self.webAuthSession = nil

        guard let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value else {
            throw GoogleAuthError.missingAuthCode
        }

        try await exchangeCodeForTokens(
            code: code,
            clientID: clientID,
            clientSecret: nil,
            redirectURI: redirectURI,
            codeVerifier: verifier
        )
    }

    // MARK: - Mode 2: Zero-Rebuild Local Loopback (127.0.0.1 + SFSafariViewController)

    private func signInWithLoopbackServer(
        clientID: String,
        clientSecret: String,
        verifier: String,
        challenge: String
    ) async throws {
        let listener: NWListener
        do {
            let params = NWParameters.tcp
            listener = try NWListener(using: params, on: .any)
        } catch {
            throw GoogleAuthError.loopbackListenerFailed(error.localizedDescription)
        }

        self.activeLoopbackListener = listener
        let queue = DispatchQueue(label: "com.idcreative.taskalarm.oauthloopback")

        // Wait until OS assigns the ephemeral localhost port
        let assignedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed, let port = listener.port?.rawValue, port > 0 {
                        resumed = true
                        continuation.resume(returning: port)
                    }
                case .failed(let err):
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: GoogleAuthError.loopbackListenerFailed(err.localizedDescription))
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }

        let redirectURI = "http://127.0.0.1:\(assignedPort)/oauth2callback"
        guard let authURL = buildGoogleAuthorizeURL(clientID: clientID, redirectURI: redirectURI, challenge: challenge) else {
            listener.cancel()
            self.activeLoopbackListener = nil
            throw GoogleAuthError.invalidAuthURL
        }

        // Present SFSafariViewController modally so our app stays active in the foreground
        let safariVC = SFSafariViewController(url: authURL)
        safariVC.modalPresentationStyle = .pageSheet
        self.activeSafariVC = safariVC
        topViewController()?.present(safariVC, animated: true)

        defer {
            listener.cancel()
            self.activeLoopbackListener = nil
            if let vc = self.activeSafariVC {
                vc.dismiss(animated: true)
                self.activeSafariVC = nil
            }
        }

        let code: String = try await withCheckedThrowingContinuation { continuation in
            var finished = false
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    guard let data, let requestText = String(data: data, encoding: .utf8) else {
                        connection.cancel()
                        return
                    }
                    let firstLine = requestText.components(separatedBy: "\r\n").first ?? ""
                    let parts = firstLine.split(separator: " ")
                    let path = parts.count >= 2 ? String(parts[1]) : "/"

                    guard path.hasPrefix("/oauth2callback") else {
                        let emptyResp = "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n"
                        connection.send(content: Data(emptyResp.utf8), completion: .contentProcessed { _ in
                            connection.cancel()
                        })
                        return
                    }

                    let fullURL = URL(string: "http://127.0.0.1:\(assignedPort)\(path)")
                    let extractedCode = fullURL.flatMap {
                        URLComponents(url: $0, resolvingAgainstBaseURL: false)?
                            .queryItems?.first(where: { $0.name == "code" })?.value
                    }

                    let htmlBody = """
                    <!DOCTYPE html><html lang="th"><head><meta charset="utf-8">
                    <meta name="viewport" content="width=device-width,initial-scale=1">
                    <title>เชื่อมต่อสำเร็จ</title>
                    <style>body{font-family:-apple-system,sans-serif;background:#111;color:#fff;text-align:center;padding:48px 20px;}
                    .card{background:#1e1e1e;border-radius:16px;padding:28px;max-width:360px;margin:0 auto;}
                    h2{color:#ff7a00;margin-top:0;}</style></head>
                    <body><div class="card"><h2>เชื่อมต่อ Google Tasks สำเร็จ!</h2>
                    <p>กำลังพากลับเข้าแอปปลุกงานอัตโนมัติครับ...</p></div></body></html>
                    """
                    let bodyData = Data(htmlBody.utf8)
                    let header = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
                    var responseData = Data(header.utf8)
                    responseData.append(bodyData)

                    connection.send(content: responseData, completion: .contentProcessed { _ in
                        connection.cancel()
                        if !finished {
                            finished = true
                            if let extractedCode, !extractedCode.isEmpty {
                                continuation.resume(returning: extractedCode)
                            } else {
                                continuation.resume(throwing: GoogleAuthError.missingAuthCode)
                            }
                        }
                    })
                }
            }
        }

        try await exchangeCodeForTokens(
            code: code,
            clientID: clientID,
            clientSecret: clientSecret.isEmpty ? nil : clientSecret,
            redirectURI: redirectURI,
            codeVerifier: verifier
        )
    }

    // MARK: - Token Exchange & Automatic Refresh

    func validAccessToken() async throws -> String {
        guard var stored = KeychainHelper.readCodable(StoredGoogleTokens.self, account: tokensKeychainAccount) else {
            throw GoogleAuthError.notSignedIn
        }

        // Return cached access token if valid for at least another 60 seconds
        if stored.expiresAt.timeIntervalSinceNow > 60 {
            return stored.accessToken
        }

        // Refresh using refresh_token
        let clientID = oauthConfig.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            throw GoogleAuthError.missingClientID
        }

        var params: [String: String] = [
            "client_id": clientID,
            "refresh_token": stored.refreshToken,
            "grant_type": "refresh_token"
        ]
        let secret = oauthConfig.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if oauthConfig.mode == .loopbackDesktop && !secret.isEmpty {
            params["client_secret"] = secret
        }

        let refreshed = try await postTokenRequest(params: params)
        stored.accessToken = refreshed.access_token
        stored.expiresAt = Date().addingTimeInterval(TimeInterval(refreshed.expires_in))
        if let newRefresh = refreshed.refresh_token, !newRefresh.isEmpty {
            stored.refreshToken = newRefresh
        }
        KeychainHelper.saveCodable(stored, account: tokensKeychainAccount)
        return stored.accessToken
    }

    private func exchangeCodeForTokens(
        code: String,
        clientID: String,
        clientSecret: String?,
        redirectURI: String,
        codeVerifier: String
    ) async throws {
        var params: [String: String] = [
            "client_id": clientID,
            "code": code,
            "code_verifier": codeVerifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        if let clientSecret, !clientSecret.isEmpty {
            params["client_secret"] = clientSecret
        }

        let tokenResp = try await postTokenRequest(params: params)
        let existing = KeychainHelper.readCodable(StoredGoogleTokens.self, account: tokensKeychainAccount)
        let refreshToken = tokenResp.refresh_token ?? existing?.refreshToken ?? ""

        let email = await fetchUserEmail(accessToken: tokenResp.access_token)
        let stored = StoredGoogleTokens(
            accessToken: tokenResp.access_token,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(TimeInterval(tokenResp.expires_in)),
            userEmail: email
        )
        KeychainHelper.saveCodable(stored, account: tokensKeychainAccount)
        self.isSignedIn = true
        self.connectedEmail = email
    }

    private func postTokenRequest(params: [String: String]) async throws -> GoogleTokenExchangeResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var comps = URLComponents()
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw GoogleAuthError.tokenExchangeFailed(body)
        }
        return try JSONDecoder().decode(GoogleTokenExchangeResponse.self, from: data)
    }

    private func fetchUserEmail(accessToken: String) async -> String? {
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let info = try? JSONDecoder().decode(GoogleUserInfoResponse.self, from: data) else {
            return nil
        }
        return info.email
    }

    private func buildGoogleAuthorizeURL(clientID: String, redirectURI: String, challenge: String) -> URL? {
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        let scopes = [
            "https://www.googleapis.com/auth/tasks",
            "https://www.googleapis.com/auth/calendar.readonly",
            "https://www.googleapis.com/auth/userinfo.email"
        ].joined(separator: " ")

        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        return components?.url
    }

    private func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first else {
            return nil
        }
        var top = window.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    // MARK: - PKCE S256 Helpers

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func generateCodeChallenge(from verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension GoogleAuthManager: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) {
            return keyWindow
        }
        if let firstScene = scenes.first {
            return ASPresentationAnchor(windowScene: firstScene)
        }
        return ASPresentationAnchor()
    }
}
