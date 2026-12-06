Describe 'Format-Size (Tray)' -Tag 'Tray' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Tray.psm1') -Force -DisableNameChecking
    }

    It 'formatiert Kilobyte' {
        Format-Size -Bytes 500KB | Should -Be '500 KB'
    }

    It 'formatiert Megabyte mit einer Nachkommastelle' {
        Format-Size -Bytes (1.5MB) | Should -Match '^1,5 MB$|^1\.5 MB$'
    }

    It 'formatiert Gigabyte mit zwei Nachkommastellen' {
        Format-Size -Bytes 2GB | Should -Match '^2,00 GB$|^2\.00 GB$'
    }

    It 'formatiert kleine Werte als KB' {
        Format-Size -Bytes 10 | Should -Be '0 KB'
    }
}

Describe 'Get-TraySignature (Tray)' -Tag 'Tray' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Tray.psm1') -Force -DisableNameChecking

        function New-TestState {
            $channels = @{
                kanal1 = @{ Enabled = $true; IsLive = $false; Title = 'Titel A'; ApiError = $false; LastCheck = (Get-Date); Process = $null; OfflineCount = 0 }
                kanal2 = @{ Enabled = $true; IsLive = $true; Title = 'Titel B'; ApiError = $false; LastCheck = (Get-Date); Process = $null; OfflineCount = 0 }
            }
            return @{
                Config      = @{ PollInterval = 30 }
                IsPaused    = $false
                ConfigError = $null
                Channels    = $channels
            }
        }
    }

    It 'gibt bei unverändertem Zustand dieselbe Signatur zurück' {
        $state = New-TestState
        $sorted = @('kanal1', 'kanal2')
        $sig1 = Get-TraySignature -State $state -Sorted $sorted
        $sig2 = Get-TraySignature -State $state -Sorted $sorted
        $sig2 | Should -Be $sig1
    }

    It 'ändert sich, wenn ein Kanal live geht' {
        $state = New-TestState
        $sorted = @('kanal1', 'kanal2')
        $sig1 = Get-TraySignature -State $state -Sorted $sorted
        $state.Channels.kanal1.IsLive = $true
        $sig2 = Get-TraySignature -State $state -Sorted $sorted
        $sig2 | Should -Not -Be $sig1
    }

    It 'ändert sich, wenn ein Kanal deaktiviert wird' {
        $state = New-TestState
        $sorted = @('kanal1', 'kanal2')
        $sig1 = Get-TraySignature -State $state -Sorted $sorted
        $state.Channels.kanal2.Enabled = $false
        $sig2 = Get-TraySignature -State $state -Sorted $sorted
        $sig2 | Should -Not -Be $sig1
    }

    It 'ändert sich bei Konfigurationsfehler' {
        $state = New-TestState
        $sorted = @('kanal1', 'kanal2')
        $sig1 = Get-TraySignature -State $state -Sorted $sorted
        $state.ConfigError = 'Testfehler'
        $sig2 = Get-TraySignature -State $state -Sorted $sorted
        $sig2 | Should -Not -Be $sig1
    }

    It 'enthält den Kanalnamen' {
        $state = New-TestState
        $sig = Get-TraySignature -State $state -Sorted @('kanal1', 'kanal2')
        $sig | Should -Match 'kanal1'
        $sig | Should -Match 'kanal2'
    }

    It 'enthält den Titel eines live gehenden Kanals' {
        $state = New-TestState
        $state.Channels.kanal1.IsLive = $true
        $sig = Get-TraySignature -State $state -Sorted @('kanal1', 'kanal2')
        $sig | Should -Match 'Titel A'
    }
}
