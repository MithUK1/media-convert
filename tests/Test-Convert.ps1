<#
    Converts a synthetic MP3 and MP4 with every preset and checks the WAV headers.
    Needs ffmpeg on the PATH only to make the test inputs; the app itself does not use it.
    Run with: powershell.exe -STA -File tests\Test-Convert.ps1
#>
$root = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $root 'MediaConvert.ps1'

# Pull the converter source out of the app script without starting the window.
$ast = [Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
$fn = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-ConverterSource' }, $true)
. ([scriptblock]::Create($fn.Extent.Text))
$presets = @(
    [pscustomobject]@{ Id = 'phone'; Rate = 8000; Channels = 1; Bits = 16 },
    [pscustomobject]@{ Id = 'speech'; Rate = 16000; Channels = 1; Bits = 16 },
    [pscustomobject]@{ Id = 'cd'; Rate = 44100; Channels = 2; Bits = 16 },
    [pscustomobject]@{ Id = 'video'; Rate = 48000; Channels = 2; Bits = 24 }
)
Add-Type -TypeDefinition (Get-ConverterSource) -Language CSharp

$work = Join-Path ([IO.Path]::GetTempPath()) ('mc-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work | Out-Null
$ffmpeg = (Get-Command ffmpeg -ErrorAction Stop).Source
& $ffmpeg -loglevel error -f lavfi -i 'sine=frequency=440:duration=3:sample_rate=44100' -ac 2 (Join-Path $work 'tone.mp3')
& $ffmpeg -loglevel error -f lavfi -i 'sine=frequency=880:duration=3:sample_rate=48000' -f lavfi -i 'color=c=blue:s=160x120:d=3' -shortest -c:a aac -c:v mpeg4 (Join-Path $work 'clip.mp4')

$fail = 0
foreach ($src in 'tone.mp3', 'clip.mp4') {
    foreach ($p in $presets) {
        $dst = Join-Path $work ('{0}.{1}.wav' -f $src, $p.Id)
        try {
            $secs = [MediaConvert.Converter]::ToWav((Join-Path $work $src), $dst, $p.Rate, $p.Channels, $p.Bits, 0, 0, 0, $null)
            $b = [IO.File]::ReadAllBytes($dst)
            $riff = [Text.Encoding]::ASCII.GetString($b, 0, 4)
            $ch = [BitConverter]::ToInt16($b, 22); $rate = [BitConverter]::ToInt32($b, 24); $bits = [BitConverter]::ToInt16($b, 34)
            $dataLen = [BitConverter]::ToInt32($b, 40)
            $expected = $p.Rate * $p.Channels * ($p.Bits / 8) * 3
            $ok = ($riff -eq 'RIFF') -and $ch -eq $p.Channels -and $rate -eq $p.Rate -and $bits -eq $p.Bits -and ($b.Length - 44) -eq $dataLen -and [math]::Abs($dataLen - $expected) -lt ($expected * 0.1)
            '{0,-5} {1,-9} {2,-7} {3} ch {4} Hz {5} bit  {6:N1}s  {7} bytes' -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $src, $p.Id, $ch, $rate, $bits, $secs, $b.Length
            if (-not $ok) { $fail++ }
        } catch {
            'FAIL  {0} {1}: {2}' -f $src, $p.Id, $_.Exception.Message
            $fail++
        }
    }
}
Remove-Item -LiteralPath $work -Recurse -Force
if ($fail) { "$fail failed"; exit 1 } else { 'All passed' }
