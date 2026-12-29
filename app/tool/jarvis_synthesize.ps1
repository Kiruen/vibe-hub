# Run after dart tool/jarvis_audio_cases.dart. Never capture a microphone.
param([switch]$Ui,[switch]$Tail)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Speech
$dir = Join-Path $PSScriptRoot '../build/jarvis-audio'
$manifest = if ($Tail) { 'tail-manifest.json' } elseif ($Ui) { 'ui-manifest.json' } else { 'manifest.json' }
$cases = Get-Content -LiteralPath "$dir/$manifest" -Raw -Encoding UTF8 | ConvertFrom-Json
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
$format = New-Object System.Speech.AudioFormat.SpeechAudioFormatInfo(16000, 16, 1)
try {
    $voices = @($synth.GetInstalledVoices() | Where-Object {
        $_.Enabled -and $_.VoiceInfo.Culture.Name -eq 'zh-CN'
    } | ForEach-Object { $_.VoiceInfo.Name })
    if (!$voices.Count) { throw 'Install a Mandarin SAPI voice first' }
    foreach ($case in $cases) {
        $voice = $voices[([math]::Floor($case.id / 5) + $case.id) % $voices.Count]
        $synth.SelectVoice($voice)
        $synth.Rate = $case.id % 3
        $pcm = New-Object System.IO.MemoryStream
        try {
            $synth.SetOutputToAudioStream($pcm, $format)
            $synth.Speak($case.text)
            $synth.SetOutputToNull()
            if ($pcm.Length -lt 16000) { throw "Short clip $($case.id)" }
            [IO.File]::WriteAllBytes("$dir/$($case.id).pcm", $pcm.ToArray())
            "$($case.id) $voice $($synth.Rate) $($pcm.Length)"
        } finally { $pcm.Dispose() }
    }
} finally { $synth.Dispose() }
