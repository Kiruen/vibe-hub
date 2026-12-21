# Inspect compiled Dart code for connection values without printing credentials.
function Assert-ApkConfig {
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$Private,
        [string[]]$Values = @()
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Path).Path)
    try {
        $binaries = @($archive.Entries | Where-Object FullName -like 'lib/*/libapp.so')
        if ($binaries.Count -eq 0) { throw 'APK has no compiled Flutter application' }
        foreach ($entry in $binaries) {
            $reader = [IO.StreamReader]::new($entry.Open(), [Text.Encoding]::ASCII)
            try { $binary = $reader.ReadToEnd() } finally { $reader.Dispose() }
            foreach ($value in $Values) {
                if ([string]::IsNullOrEmpty($value)) { continue }
                if ($binary.Contains($value) -ne [bool]$Private) {
                    throw 'APK connection configuration verification failed'
                }
            }
        }
    } finally { $archive.Dispose() }
}
