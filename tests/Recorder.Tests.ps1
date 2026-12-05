Describe 'ConvertTo-ArgumentString (Recorder)' -Tag 'Recorder' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Recorder.psm1') -Force -DisableNameChecking
    }

    It 'verbindet einfache Argumente ohne Anfuehrungszeichen' {
        ConvertTo-ArgumentString -Items @('--no-progress', 'https://www.twitch.tv/x') |
            Should -Be '--no-progress https://www.twitch.tv/x'
    }

    It 'zitiert Argumente mit Leerzeichen' {
        ConvertTo-ArgumentString -Items @('-o', 'C:\out dir\file name.mp4') |
            Should -Be '-o "C:\out dir\file name.mp4"'
    }

    It 'maskiert Anfuehrungszeichen im Argument' {
        ConvertTo-ArgumentString -Items @('say "hi"') |
            Should -Be '"say \"hi\""'
    }

    It 'verdoppelt abschliessende Backslashes innerhalb von Anfuehrungszeichen' {
        ConvertTo-ArgumentString -Items @('C:\path with space\') |
            Should -Be '"C:\path with space\\"'
    }

    It 'zitiert leere Argumente' {
        ConvertTo-ArgumentString -Items @('') | Should -Be '""'
    }
}

Describe 'Get-SafeFileName (Recorder)' -Tag 'Recorder' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Recorder.psm1') -Force -DisableNameChecking
    }

    It 'ersetzt Leerzeichen und Sonderzeichen' {
        Get-SafeFileName -Text 'Hello World: Test?' | Should -Be 'Hello_World_Test'
    }

    It 'wandelt Umlaute in ASCII um' {
        Get-SafeFileName -Text 'Héllo Wörld' | Should -Be 'Hello_World'
    }

    It 'kuerzt lange Titel' {
        $name = Get-SafeFileName -Text ('a' * 200) -MaxLength 80
        $name.Length | Should -BeLessOrEqual 80
    }

    It 'liefert einen Fallback fuer leere Eingabe' {
        Get-SafeFileName -Text '   ' | Should -Be 'stream'
    }
}

Describe 'Get-RecordingSize Caching (Recorder)' -Tag 'Recorder' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Recorder.psm1') -Force -DisableNameChecking
        $tmp = Join-Path $TestDrive 'rec'
        New-Item -ItemType Directory -Path $tmp | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $tmp 'p.stream.part'), [byte[]](1, 2, 3))
        $script:state = @{ Channels = @{ chan = @{ OutputFolder = $tmp; OutputPrefix = 'p'; SizeCache = $null } } }
    }

    It 'summiert die Dateien des Praefix' {
        $size = Get-RecordingSize -Channel 'chan' -State $script:state
        $size | Should -BeGreaterThan 0
        $script:state.Channels['chan'].SizeCache | Should -Not -BeNullOrEmpty
    }

    It 'liefert den Cache innerhalb von 5 Sekunden ohne neuen Scan' {
        $script:state.Channels['chan'].SizeCache = @{ Value = [int64]12345; At = (Get-Date) }
        Get-RecordingSize -Channel 'chan' -State $script:state | Should -Be 12345
    }
}

Describe 'Get-TempFileRepairPlan (Recorder)' -Tag 'Recorder' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Recorder.psm1') -Force -DisableNameChecking
        function New-TestFile {
            param([string]$Folder, [string]$Name, [int]$Bytes)
            $path = Join-Path $Folder $Name
            Set-Content -LiteralPath $path -Value ('x' * $Bytes) -NoNewline
            return (Get-Item -LiteralPath $path)
        }
    }

    It 'plant ein Umbenennen, wenn kein Ziel existiert' {
        $folder = Join-Path $TestDrive 'rec-rename'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $null = New-TestFile -Folder $folder -Name '20260101_stream.temp.mp4' -Bytes 100
        $plans = @(Get-TempFileRepairPlan -Folder $folder -Prefix '20260101_stream')
        $plans.Count | Should -Be 1
        $plans[0].Mode | Should -Be 'rename'
        $plans[0].Target | Should -Be (Join-Path $folder '20260101_stream.mp4')
    }

    It 'plant ein Ersetzen, wenn die Temp-Datei plausibel vollstaendig ist' {
        $folder = Join-Path $TestDrive 'rec-replace'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $null = New-TestFile -Folder $folder -Name '20260101_stream.mp4' -Bytes 1000
        $null = New-TestFile -Folder $folder -Name '20260101_stream.temp.mp4' -Bytes 950
        $plans = @(Get-TempFileRepairPlan -Folder $folder -Prefix '20260101_stream')
        $plans[0].Mode | Should -Be 'replace'
    }

    It 'ueberspringt eine offenbar unvollstaendige Temp-Datei' {
        $folder = Join-Path $TestDrive 'rec-skip'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $null = New-TestFile -Folder $folder -Name '20260101_stream.mp4' -Bytes 1000
        $null = New-TestFile -Folder $folder -Name '20260101_stream.temp.mp4' -Bytes 100
        $plans = @(Get-TempFileRepairPlan -Folder $folder -Prefix '20260101_stream')
        $plans[0].Mode | Should -Be 'skip'
    }

    It 'beachtet nur Dateien mit passendem Praefix' {
        $folder = Join-Path $TestDrive 'rec-prefix'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $null = New-TestFile -Folder $folder -Name 'anderer_kanal.temp.mp4' -Bytes 100
        $null = New-TestFile -Folder $folder -Name '20260101_stream.temp.mp4' -Bytes 100
        $plans = @(Get-TempFileRepairPlan -Folder $folder -Prefix '20260101_stream')
        $plans.Count | Should -Be 1
    }

    It 'liefert ohne Temp-Dateien keinen Plan' {
        $folder = Join-Path $TestDrive 'rec-empty'
        New-Item -ItemType Directory -Path $folder | Out-Null
        $null = New-TestFile -Folder $folder -Name '20260101_stream.mp4' -Bytes 100
        @(Get-TempFileRepairPlan -Folder $folder -Prefix '20260101_stream').Count | Should -Be 0
    }
}

Describe 'Get-TempFileRepairPlan ohne Praefix (Recorder)' -Tag 'Recorder' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Recorder.psm1') -Force -DisableNameChecking
    }

    It 'findet ohne Prefix alle .temp-Dateien im Ordner (Aufräumrunde nach App-Neustart)' {
        $folder = Join-Path $TestDrive 'rec-generic'
        New-Item -ItemType Directory -Path $folder | Out-Null
        Set-Content -LiteralPath (Join-Path $folder '20260101_anderer_stream.temp.mp4') -Value ('x' * 100)
        Set-Content -LiteralPath (Join-Path $folder '20260102_noch_ein_stream.temp.mp4') -Value ('x' * 100)
        $plans = @(Get-TempFileRepairPlan -Folder $folder)
        $plans.Count | Should -Be 2
        $plans | ForEach-Object { $_.Mode | Should -Be 'rename' }
    }

    It 'beachtet mit Prefix weiterhin nur passende Dateien' {
        $folder = Join-Path $TestDrive 'rec-generic-prefix'
        New-Item -ItemType Directory -Path $folder | Out-Null
        Set-Content -LiteralPath (Join-Path $folder 'anderer_kanal.temp.mp4') -Value ('x' * 100)
        Set-Content -LiteralPath (Join-Path $folder '20260101_stream.temp.mp4') -Value ('x' * 100)
        $plans = @(Get-TempFileRepairPlan -Folder $folder -Prefix '20260101_stream')
        $plans.Count | Should -Be 1
        $plans[0].Target | Should -Be (Join-Path $folder '20260101_stream.mp4')
    }
}
