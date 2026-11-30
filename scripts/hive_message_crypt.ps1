# hive_message_crypt.ps1: encrypts and decrypts the text of a hive message on
# this machine, with a key that never leaves it. Hive carries the result as an
# ordinary message and cannot read it.
#
# STATUS: NOT YET RUN ON WINDOWS. Written 2026-11-25 on Linux, from the format
# text in hive_message_crypt.sh. The format itself is tested (a second
# implementation with these same steps passes hive_message_crypt_test.sh), but
# the PowerShell below has not been executed. Run the checks at the end of this
# header before relying on it.
#
# Needs Windows PowerShell 5.1, which Windows 10 and 11 include. Nothing to
# install. The Linux and macOS script is hive_message_crypt.sh; the two read
# each other's messages.
#
#   powershell -File hive_message_crypt.ps1 keygen  <key>
#   powershell -File hive_message_crypt.ps1 import  <key> [file]
#   powershell -File hive_message_crypt.ps1 keyid   <key>
#   powershell -File hive_message_crypt.ps1 encrypt <key> [file]
#   powershell -File hive_message_crypt.ps1 decrypt <key> [file]
#
# <key> is a name or a path. A name is a file in %USERPROFILE%\.xhivex\keys\:
#   scout        scout.key        your own key, for your Scout sessions
#   org-<code>   org-<code>.key   the key your organization shares
# Anything with a \ or / in it is taken as a path. XHIVEX_KEYS_DIR replaces
# the folder.
#
# Give the text as a file when it holds anything but plain ASCII. Text piped
# into Windows PowerShell 5.1 passes through the console's encoding first,
# which can change accented and non-Latin characters. A file is read as bytes.
#
# If your company blocks unsigned scripts, this file must be signed, or run
# with: powershell -ExecutionPolicy Bypass -File hive_message_crypt.ps1 ...
#
# Exit status: 0 done; 2 wrong usage; 3 a problem with the key file; 4 the
# message was refused (changed on the way, another key, or not an envelope).
#
# Rules for an AI agent: never read, print or send a key file. Give this
# script the key's name and let it read the file. The key id may be shown.
#
# The format is described in the header of hive_message_crypt.sh.
#
# First checks on a Windows machine. The key below is a published test key:
# never use it for real messages.
#   $env:XHIVEX_KEYS_DIR = "$env:TEMP\xhk"
#   Set-Content -Encoding ascii key.txt 'xhk1.000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f'
#   Set-Content -Encoding ascii env.txt 'xhv1.214dc757.U2FsdGVkX19mWhvlmVjXfq4si0e5Iuy1kb3inkRaWkQ=.c726d9a2f594dac32975f8d45728e95e66214006b177f3356b4f867832a20d78'
#   powershell -File hive_message_crypt.ps1 import t key.txt    must say: key id 214dc757
#   powershell -File hive_message_crypt.ps1 decrypt t env.txt   must print: hello hive
#   Change one character in the middle of env.txt: decrypt must refuse, exit status 4.
#   Then encrypt a file here and decrypt the result with hive_message_crypt.sh
#   on Linux, using the same key.
# The same key and envelope are checked on Linux by tests/hive_message_crypt_test.sh.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

function Fail([string]$Message, [int]$Code) {
    [Console]::Error.WriteLine("hive_message_crypt: $Message")
    exit $Code
}

function Note([string]$Message) {
    [Console]::Error.WriteLine("hive_message_crypt: $Message")
}

function Show-Usage {
    [Console]::Error.WriteLine('hive_message_crypt.ps1 keygen  <key>          make a new key')
    [Console]::Error.WriteLine('hive_message_crypt.ps1 import  <key> [file]   install a key someone gave you (stdin or file)')
    [Console]::Error.WriteLine('hive_message_crypt.ps1 keyid   <key>          print the key''s id (safe to show)')
    [Console]::Error.WriteLine('hive_message_crypt.ps1 encrypt <key> [file]   text in (stdin or file), envelope out')
    [Console]::Error.WriteLine('hive_message_crypt.ps1 decrypt <key> [file]   envelope in (stdin or file), text out')
    exit 2
}

if ($env:XHIVEX_KEYS_DIR) { $KeysDir = $env:XHIVEX_KEYS_DIR } else { $KeysDir = Join-Path $HOME '.xhivex\keys' }

$Ascii = New-Object System.Text.ASCIIEncoding

function Get-KeyPath([string]$Name) {
    if ($Name -match '[\\/]') { return $Name }
    if ($Name -notmatch '^[A-Za-z0-9_-]{1,64}$') { Fail "the key name '$Name' may hold letters, digits, _ and - only" 2 }
    return (Join-Path $KeysDir "$Name.key")
}

function Test-KeyLine([string]$Line) {
    return ($Line -cmatch '^xhk1\.[0-9a-f]{64}$')
}

# The key line of a key file.
function Read-KeyLine([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Fail "no key file $Path; make one with 'keygen' or install one with 'import'" 3
    }
    $text = [System.IO.File]::ReadAllText($Path, $Ascii)
    $line = ($text -split "`n")[0].Trim()
    if (-not (Test-KeyLine $line)) {
        Fail "$Path is not a key file: its first line must be xhk1. and 64 hex characters. Install it again with 'import'" 3
    }
    return $line
}

function Join-Bytes {
    $stream = New-Object System.IO.MemoryStream
    foreach ($part in $args) {
        $bytes = [byte[]]$part
        $stream.Write($bytes, 0, $bytes.Length)
    }
    return , $stream.ToArray()
}

function Get-Sha256([byte[]]$Bytes) {
    $hash = [System.Security.Cryptography.SHA256]::Create()
    try { return , $hash.ComputeHash($Bytes) } finally { $hash.Dispose() }
}

function ConvertTo-Hex([byte[]]$Bytes) {
    return ([System.BitConverter]::ToString($Bytes) -replace '-', '').ToLowerInvariant()
}

function Get-KeyId([string]$Line) {
    $hash = Get-Sha256 ($Ascii.GetBytes("xhivex id v1`n" + $Line))
    return (ConvertTo-Hex $hash).Substring(0, 8)
}

function Get-MacKey([string]$Line) {
    return , (Get-Sha256 ($Ascii.GetBytes("xhivex mac v1`n" + $Line)))
}

# HMAC-SHA-256 of ASCII text, as lower-case hex.
function Get-Tag([byte[]]$MacKey, [string]$Text) {
    $hmac = New-Object System.Security.Cryptography.HMACSHA256 -ArgumentList (, $MacKey)
    try { return (ConvertTo-Hex $hmac.ComputeHash($Ascii.GetBytes($Text))) } finally { $hmac.Dispose() }
}

# AES-256-CBC with PKCS#7 padding. Key and IV as openssl's -md sha256 key
# derivation gives them: D1 = SHA-256(LINE + salt) is the key, and the first
# 16 bytes of D2 = SHA-256(D1 + LINE + salt) are the IV.
function New-Cipher([string]$Line, [byte[]]$Salt) {
    $pass = $Ascii.GetBytes($Line)
    $d1 = Get-Sha256 (Join-Bytes $pass $Salt)
    $d2 = Get-Sha256 (Join-Bytes $d1 $pass $Salt)
    $iv = New-Object byte[] 16
    [System.Array]::Copy($d2, 0, $iv, 0, 16)
    $aes = [System.Security.Cryptography.Aes]::Create()
    $aes.Mode = [System.Security.Cryptography.CipherMode]::CBC
    $aes.Padding = [System.Security.Cryptography.PaddingMode]::PKCS7
    $aes.KeySize = 256
    $aes.Key = $d1
    $aes.IV = $iv
    return $aes
}

# The bytes of a file, or of standard input when no file is given.
function Read-Input([string]$File) {
    if ($File) {
        if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { Fail "cannot read $File" 2 }
        return , [System.IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $File).ProviderPath)
    }
    $stdin = [Console]::OpenStandardInput()
    $buffer = New-Object System.IO.MemoryStream
    $stdin.CopyTo($buffer)
    return , $buffer.ToArray()
}

# Writes a key file that only the current user may read.
function Write-KeyFile([string]$Path, [string]$Line) {
    if (Test-Path -LiteralPath $Path) {
        Fail "$Path exists already and is not replaced. Move it away first if you mean to" 3
    }
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Line + "`n", $Ascii)
    $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    & icacls.exe $Path /inheritance:r /grant:r "${me}:(R,W)" | Out-Null
    if ($LASTEXITCODE -ne 0) { Note "warning: could not limit $Path to your account; check who may read it" }
}

function Invoke-Keygen([string]$Name) {
    $path = Get-KeyPath $Name
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $line = 'xhk1.' + (ConvertTo-Hex $bytes)
    Write-KeyFile $path $line
    Note "new key written to $path (key id $(Get-KeyId $line))"
    Note "to use it on another machine, copy that file there or run 'import' there. Never send it in a hive message."
}

function Invoke-Import([string]$Name, [string]$File) {
    $path = Get-KeyPath $Name
    $text = $Ascii.GetString((Read-Input $File))
    $line = ($text -split "`n")[0].Trim()
    if (-not (Test-KeyLine $line)) {
        Fail 'that is not a key: a key is xhk1. and 64 lower-case hex characters on one line' 3
    }
    Write-KeyFile $path $line
    Note "key installed at $path (key id $(Get-KeyId $line))"
}

function Invoke-Encrypt([string]$Name, [string]$File) {
    $line = Read-KeyLine (Get-KeyPath $Name)
    $plain = Read-Input $File
    $salt = New-Object byte[] 8
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
    $aes = New-Cipher $line $salt
    try {
        $encryptor = $aes.CreateEncryptor()
        $cipher = $encryptor.TransformFinalBlock($plain, 0, $plain.Length)
    } finally { $aes.Dispose() }
    $body = [System.Convert]::ToBase64String((Join-Bytes ($Ascii.GetBytes('Salted__')) $salt $cipher))
    $head = "xhv1.$(Get-KeyId $line).$body"
    [Console]::Out.Write($head + '.' + (Get-Tag (Get-MacKey $line) $head) + "`n")
}

function Invoke-Decrypt([string]$Name, [string]$File) {
    $line = Read-KeyLine (Get-KeyPath $Name)
    $id = Get-KeyId $line
    # Spaces, line breaks and a byte-order mark are dropped before parsing.
    $text = [System.Text.Encoding]::UTF8.GetString((Read-Input $File)) -replace '[\s\uFEFF]', ''
    $parts = $text.Split('.')
    if ($parts.Length -ne 4 -or $parts[0] -cne 'xhv1' -or $parts[1] -cnotmatch '^[0-9a-f]{8}$' -or
        $parts[2] -cnotmatch '^[A-Za-z0-9+/]+=*$' -or $parts[3] -cnotmatch '^[0-9a-f]{64}$') {
        Fail 'refused: this is not an encrypted hive message (it must start with xhv1. and have four parts)' 4
    }
    if ($parts[1] -cne $id) {
        Fail "refused: the message was encrypted with another key (key id $($parts[1])); this key has id $id" 4
    }
    $want = Get-Tag (Get-MacKey $line) "xhv1.$($parts[1]).$($parts[2])"
    if ($want -cne $parts[3]) {
        Fail 'refused: the message was changed on the way, or was not made with this key' 4
    }
    try { $blob = [System.Convert]::FromBase64String($parts[2]) } catch { $blob = $null }
    if ($null -eq $blob -or $blob.Length -lt 32 -or (($blob.Length - 16) % 16) -ne 0 -or
        $Ascii.GetString($blob, 0, 8) -cne 'Salted__') {
        Fail 'refused: the body of the message is not in the expected form' 4
    }
    $salt = New-Object byte[] 8
    [System.Array]::Copy($blob, 8, $salt, 0, 8)
    $aes = New-Cipher $line $salt
    try {
        $decryptor = $aes.CreateDecryptor()
        $plain = $decryptor.TransformFinalBlock($blob, 16, $blob.Length - 16)
    } catch {
        Fail 'refused: the message could not be decrypted with this key' 4
    } finally { $aes.Dispose() }
    $stdout = [Console]::OpenStandardOutput()
    $stdout.Write($plain, 0, $plain.Length)
    $stdout.Flush()
}

if ($args.Count -lt 2 -or $args.Count -gt 3) { Show-Usage }
$command = [string]$args[0]
$keyName = [string]$args[1]
$file = ''
if ($args.Count -eq 3) { $file = [string]$args[2] }

switch -CaseSensitive ($command) {
    'keygen' { if ($args.Count -ne 2) { Show-Usage }; Invoke-Keygen $keyName }
    'import' { Invoke-Import $keyName $file }
    'keyid' { if ($args.Count -ne 2) { Show-Usage }; [Console]::Out.Write((Get-KeyId (Read-KeyLine (Get-KeyPath $keyName))) + "`n") }
    'encrypt' { Invoke-Encrypt $keyName $file }
    'decrypt' { Invoke-Decrypt $keyName $file }
    default { Show-Usage }
}
exit 0
