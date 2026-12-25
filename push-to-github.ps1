param(
    [Parameter(Mandatory=$true)]
    [string]$RepoUrl
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot

if (-not (Test-Path '.git')) {
    git init
    git branch -M main
}

$uName = git config user.name
if (-not $uName) { git config user.name "Ball" }
$uEmail = git config user.email
if (-not $uEmail) { git config user.email "ball@users.noreply.github.com" }

git add -A
$status = git status --porcelain
if ($status) {
    $msg = "Initial TaskAlarm iOS app (AlarmKit + Google Tasks API)`n`nCo-authored-by: OpenBot <335604065+openbotgit[bot]@users.noreply.github.com>"
    git commit -m $msg
}

$remotes = git remote
if ($remotes -contains 'origin') {
    git remote set-url origin $RepoUrl
} else {
    git remote add origin $RepoUrl
}

git push -u origin main
Write-Host "อัปโหลดขึ้น GitHub สำเร็จ! เปิดแท็บ Actions ใน GitHub เพื่อรอรับไฟล์ TaskAlarm-Unsigned.ipa ได้เลยครับ" -ForegroundColor Green