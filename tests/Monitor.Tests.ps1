Describe 'Update-RuntimeConfig (Monitor)' -Tag 'Monitor' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\modules\Logging.psm1') -Force -DisableNameChecking
        Import-Module (Join-Path $PSScriptRoot '..\modules\Config.psm1') -Force -DisableNameChecking
        Import-Module (Join-Path $PSScriptRoot '..\modules\Monitor.psm1') -Force -DisableNameChecking
    }

    It 'nimmt neue Kanaele auf und entfernt sofort nicht mehr konfigurierte' {
        $state = @{
            Channels   = @{ alt = New-ChannelState -Name 'alt' }
            StatePath  = (Join-Path $TestDrive 'state.json')
            Timers     = @{}
            IsRunning  = $false
            ConfigError = 'alter Fehler'
        }
        $new = @{ Channels = @('neu'); LogLevel = 'INFO'; PollInterval = 60; EnvironmentErrors = @() }

        Update-RuntimeConfig -State $state -NewConfig $new

        $state.Channels.ContainsKey('neu') | Should -Be $true
        $state.Channels.ContainsKey('alt') | Should -Be $false
        $state.ConfigError | Should -BeNullOrEmpty
    }

    It 'behaelt entfernte Kanaele mit laufender Aufnahme (Aufraeumen passiert spaeter)' {
        $cs = New-ChannelState -Name 'laufend'
        $cs.Process = [pscustomobject]@{}
        $state = @{
            Channels  = @{ laufend = $cs }
            StatePath = (Join-Path $TestDrive 'state.json')
            Timers    = @{}
            IsRunning = $false
        }
        $new = @{ Channels = @(); LogLevel = 'INFO'; PollInterval = 60; EnvironmentErrors = @() }

        Update-RuntimeConfig -State $state -NewConfig $new

        $state.Channels.ContainsKey('laufend') | Should -Be $true
        $state.Channels['laufend'].Enabled | Should -Be $false
    }
}
