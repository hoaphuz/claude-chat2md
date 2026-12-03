<#
.SYNOPSIS
    Build claude-chat2md và đóng gói bản portable.

.DESCRIPTION
    Bản chạy được ghi đè vào -OutDir (không tách thư mục theo phiên bản; thư mục
    'logs' có sẵn ở đó được giữ nguyên). File .zip kèm số phiên bản vẫn nằm trong dist\.

.EXAMPLE
    .\build.ps1                 # go vet + go test + build + chép vào OutDir + zip vào dist\
    .\build.ps1 -SkipBuild      # chỉ đóng gói lại từ exe đã build
    .\build.ps1 -NoZip          # không tạo file .zip
    .\build.ps1 -OutDir D:\Apps\claude-chat2md   # chép bản chạy vào thư mục khác
    .\build.ps1 -Release        # build như trên, rồi push code + tag v<VERSION> lên GitHub
                                # để GitHub Actions dựng bản phát hành (release.yml)
    .\build.ps1 -Release -GitExe C:\Tools\Git\cmd\git.exe   # git không có trong PATH
#>
[CmdletBinding()]
param(
    [string]$Version,
    [string]$OutDir = 'D:\Program\Portable\claude-chat2md\build',
    [switch]$SkipBuild,
    [switch]$NoZip,
    [switch]$Release,
    [string]$GitExe
)

$ErrorActionPreference = 'Stop'
$Root    = $PSScriptRoot
$AppName = 'claude-chat2md'

# Phiên bản mặc định: file VERSION (nguồn duy nhất)
if (-not $Version) {
    $Version = (Get-Content (Join-Path $Root 'VERSION') -Raw -Encoding UTF8).Trim()
    if (-not $Version) { throw 'VERSION file is empty.' }
}
$ExeSrc  = Join-Path $Root "build\$AppName.exe"
$DistDir = Join-Path $Root 'dist'
$PkgName = "$AppName-portable-$Version"

function Step($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

# Chạy git, dừng script nếu lỗi; trả về stdout.
function Invoke-Git {
    # git ghi tiến trình ra stderr; khi stderr bị chuyển hướng, PowerShell 5.1 với 'Stop'
    # coi đó là lỗi. Chỉ dựa vào mã thoát.
    $ErrorActionPreference = 'Continue'
    $out = & $script:Git -C $Root @args
    if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed." }
    $out
}

# -Release: kiểm tra trước khi build để không mất công build rồi mới báo lỗi.
if ($Release) {
    Step 'Kiểm tra trước khi phát hành'
    $script:Git = $GitExe
    if (-not $script:Git) {
        $cmd = Get-Command git -ErrorAction SilentlyContinue
        if ($cmd) { $script:Git = $cmd.Source }
        elseif (Test-Path "$env:ProgramFiles\Git\cmd\git.exe") { $script:Git = "$env:ProgramFiles\Git\cmd\git.exe" }
        else { throw 'git not found. Add it to PATH or pass -GitExe <path to git.exe>.' }
    }
    $fileVersion = (Get-Content (Join-Path $Root 'VERSION') -Raw -Encoding UTF8).Trim()
    if ($Version -ne $fileVersion) { throw "-Version $Version differs from VERSION ($fileVersion); the release workflow requires them to match." }
    $Tag = "v$Version"
    $changelog = Get-Content (Join-Path $Root 'CHANGELOG.md') -Encoding UTF8
    if (-not ($changelog | Where-Object { $_.StartsWith("## $Version ") })) { throw "CHANGELOG.md has no '## $Version ' section." }
    if (Invoke-Git status --porcelain --untracked-files=no) { throw 'Uncommitted changes. Commit them first: the release is built from the committed code.' }
    $Branch = Invoke-Git rev-parse --abbrev-ref HEAD
    if ($Branch -eq 'HEAD') { throw 'Detached HEAD: check out a branch first.' }
    if (Invoke-Git tag --list $Tag) { throw "Tag $Tag already exists locally. Bump VERSION, or delete the tag: git tag -d $Tag" }
    if (Invoke-Git ls-remote --tags origin "refs/tags/$Tag") { throw "Tag $Tag already exists on GitHub. Bump VERSION first." }
    Write-Host "Sẽ phát hành $Tag từ nhánh $Branch."
}

if (-not $SkipBuild) {
    Push-Location $Root
    try {
        Step 'Sinh tài nguyên icon (rsrc_windows_amd64.syso)'
        go run ./tools/mkrsrc
        if ($LASTEXITCODE -ne 0) { throw 'mkrsrc failed.' }

        Step 'go vet + go test'
        go vet ./...
        if ($LASTEXITCODE -ne 0) { throw 'go vet failed.' }
        go test ./...
        if ($LASTEXITCODE -ne 0) { throw 'go test failed.' }

        Step 'go build (windows/amd64, GUI)'
        $env:GOOS = 'windows'; $env:GOARCH = 'amd64'
        go build -trimpath -ldflags "-H=windowsgui -s" -o $ExeSrc .
        if ($LASTEXITCODE -ne 0) { throw 'go build failed.' }
    }
    finally {
        Remove-Item Env:GOOS, Env:GOARCH -ErrorAction SilentlyContinue
        Pop-Location
    }
}

if (-not (Test-Path $ExeSrc)) { throw "Exe not found: $ExeSrc" }

$ReadmeText = @"
$AppName - phiên bản $Version
================================
- Chạy $AppName.exe, chọn thư mục dữ liệu chat (mặc định %USERPROFILE%\.claude\projects)
  và thư mục lưu file Markdown, rồi bấm "Chuyển đổi".
- Dữ liệu gốc chỉ được đọc, không bị sửa hay xóa.
- File Markdown xuất ra chứa nguyên nội dung chat: xem lại trước khi chia sẻ.
- Nhật ký ở thư mục 'logs' cạnh file exe (hoặc %LOCALAPPDATA%\$AppName\logs nếu không có quyền ghi),
  tự xóa sau 7 ngày. Nút "Mở thư mục log" trong ứng dụng mở thẳng thư mục này.
- Cài đặt (nguồn và thư mục lưu tệp Markdown dùng lần cuối, cùng lịch sử gần đây) ở file settings.json
  cạnh file exe (hoặc %APPDATA%\$AppName nếu không có quyền ghi). Khi cập nhật bản mới, chỉ
  chép đè file exe để giữ lại cài đặt và nhật ký.
"@

# Chép exe + hướng dẫn vào một thư mục (ghi đè file cũ, không xóa thư mục)
function Write-Package($dir) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Copy-Item $ExeSrc $dir -Force
    $ReadmeText | Set-Content -Path (Join-Path $dir 'DOC-TRUOC.txt') -Encoding UTF8
}

Step "Chép bản chạy vào: $OutDir"
Write-Package $OutDir

if (-not $NoZip) {
    $Zip = Join-Path $DistDir "$PkgName.zip"
    Step "Nén: $Zip"
    # Chỉ lấy exe + hướng dẫn từ OutDir (bỏ qua logs), đặt trong thư mục tên có phiên bản
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
    if (Test-Path $Zip) { Remove-Item $Zip -Force }
    $Archive = [IO.Compression.ZipFile]::Open($Zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in "$AppName.exe", 'DOC-TRUOC.txt') {
            [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $Archive, (Join-Path $OutDir $name), "$PkgName/$name",
                [IO.Compression.CompressionLevel]::Optimal) | Out-Null
        }
    }
    finally {
        $Archive.Dispose()
    }
}

if ($Release) {
    Step "Push nhánh $Branch và tag $Tag lên GitHub"
    Invoke-Git push origin $Branch
    Invoke-Git tag -a $Tag -m "Release $Tag"
    Invoke-Git push origin $Tag
    $repo = (Invoke-Git remote get-url origin) -replace '\.git$', ''
    if ($repo -match '^https://github\.com/') {
        Write-Host "GitHub Actions đang dựng bản phát hành: $repo/actions"
        Write-Host "Xong sau vài phút tại: $repo/releases/tag/$Tag"
    }
}

Step "Hoàn tất: $OutDir"
