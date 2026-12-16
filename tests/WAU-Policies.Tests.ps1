BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:PolicyScript = Join-Path -Path $script:RepoRoot -ChildPath 'Sources\Winget-AutoUpdate\WAU-Policies.ps1'

    function Write-ToLog {
        param([String]$LogMsg, [String]$LogColor = 'White', [Switch]$IsHeader)
    }
}

Describe 'WAU-Policies.ps1' {
    BeforeEach {
        $script:TestInstallRoot = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString())
        New-Item -ItemType Directory -Path $script:TestInstallRoot -Force | Out-Null
        $script:ExpectedLogFile = Join-Path -Path $script:TestInstallRoot -ChildPath 'logs\LatestAppliedSettings.txt'
        $installRoot = $script:TestInstallRoot

        Mock Get-ItemProperty {
            param($Path)
            $pathList = @($Path)
            if ($pathList -contains 'HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate') {
                return [PSCustomObject]@{
                    WAU_UpdatesAtLogon   = 1
                    WAU_UpdatesInterval  = 'Daily'
                    WAU_UpdatesAtTime    = '06:00:00'
                    WAU_UpdatesTimeDelay = '00:30'
                }
            }
            return [PSCustomObject]@{
                InstallLocation = $installRoot
                ProductVersion  = '2.0.0'
            }
        }.GetNewClosure()

        Mock Set-ScheduledTask {
            param($TaskPath, $TaskName, $Trigger)
            return [PSCustomObject]@{
                TaskPath = $TaskPath
                TaskName = $TaskName
                Triggers = $Trigger
            }
        }
    }

    Context 'Scheduled task discovery' {
        It 'Queries \WAU\ task path first and updates triggers on config drift' {
            Mock Get-ScheduledTask {
                param($TaskPath, $TaskName)
                if ($TaskPath -eq '\WAU\' -and $TaskName -eq 'Winget-AutoUpdate') {
                    return [PSCustomObject]@{
                        TaskPath = '\WAU\'
                        TaskName = 'Winget-AutoUpdate'
                        Triggers = @()
                    }
                }
                return $null
            }
            Mock schtasks { throw 'schtasks fallback should not be called' }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript

            $LASTEXITCODE | Should -Be 0
            Should -Invoke Get-ScheduledTask -Times 1 -ParameterFilter { $TaskPath -eq '\WAU\' -and $TaskName -eq 'Winget-AutoUpdate' }
            Should -Invoke Set-ScheduledTask -Times 1 -ParameterFilter { $TaskPath -eq '\WAU\' -and $TaskName -eq 'Winget-AutoUpdate' }
            Test-Path -Path $script:ExpectedLogFile | Should -BeTrue
            Get-Content -Path $script:ExpectedLogFile -Raw | Should -Match 'Latest applied settings:'
        }

        It 'Falls back to schtasks XML when Get-ScheduledTask fails with 0x80070002' {
            Mock Get-ScheduledTask {
                throw [System.Runtime.InteropServices.COMException]::new('The system cannot find the file specified. (0x80070002)', [int]0x80070002)
            }
            Mock schtasks {
                $global:LASTEXITCODE = 0
                return @(
                    '<?xml version="1.0" encoding="UTF-16"?>',
                    '<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">',
                    '  <Triggers>',
                    '    <CalendarTrigger>',
                    '      <StartBoundary>2026-01-01T08:00:00</StartBoundary>',
                    '      <ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay>',
                    '    </CalendarTrigger>',
                    '  </Triggers>',
                    '</Task>'
                )
            }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript

            $LASTEXITCODE | Should -Be 0
            Should -Invoke schtasks -Times 1
            Should -Invoke Set-ScheduledTask -Times 1 -ParameterFilter { $TaskPath -eq '\WAU\' -and $TaskName -eq 'Winget-AutoUpdate' }
            Test-Path -Path $script:ExpectedLogFile | Should -BeTrue
            Get-Content -Path $script:ExpectedLogFile -Raw | Should -Match 'WAU_UpdatesInterval'
        }

        It 'Skips Set-ScheduledTask when schtasks XML matches GPO settings' {
            Mock Get-ScheduledTask {
                throw [System.Runtime.InteropServices.COMException]::new('The system cannot find the file specified. (0x80070002)', [int]0x80070002)
            }
            Mock schtasks {
                $global:LASTEXITCODE = 0
                return @(
                    '<?xml version="1.0" encoding="UTF-16"?>',
                    '<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">',
                    '  <Triggers>',
                    '    <LogonTrigger />',
                    '    <CalendarTrigger>',
                    '      <StartBoundary>2026-01-01T06:00:00</StartBoundary>',
                    '      <RandomDelay>PT30M</RandomDelay>',
                    '      <ScheduleByDay><DaysInterval>1</DaysInterval></ScheduleByDay>',
                    '    </CalendarTrigger>',
                    '  </Triggers>',
                    '</Task>'
                )
            }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript

            $LASTEXITCODE | Should -Be 0
            Should -Invoke Set-ScheduledTask -Times 0
            Test-Path -Path $script:ExpectedLogFile | Should -BeTrue
        }

        It 'Parses Weekly XML trigger and falls back to root task path when \WAU\ lookup misses' {
            Mock Get-ScheduledTask {
                throw [System.Runtime.InteropServices.COMException]::new('The system cannot find the file specified. (0x80070002)', [int]0x80070002)
            }
            Mock schtasks {
                param($a, $b, $tn)
                if ($tn -eq '\WAU\Winget-AutoUpdate') {
                    $global:LASTEXITCODE = 1
                    return $null
                }
                $global:LASTEXITCODE = 0
                return @(
                    '<?xml version="1.0" encoding="UTF-16"?>',
                    '<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">',
                    '  <Triggers>',
                    '    <CalendarTrigger>',
                    '      <StartBoundary>2026-01-01T06:00:00</StartBoundary>',
                    '      <RandomDelay>PT30M</RandomDelay>',
                    '      <ScheduleByWeek><WeeksInterval>2</WeeksInterval></ScheduleByWeek>',
                    '    </CalendarTrigger>',
                    '  </Triggers>',
                    '</Task>'
                )
            }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript

            $LASTEXITCODE | Should -Be 0
            Should -Invoke schtasks -Times 2
            Should -Invoke Set-ScheduledTask -Times 1 -ParameterFilter { $TaskPath -eq '\' -and $TaskName -eq 'Winget-AutoUpdate' }
            Test-Path -Path $script:ExpectedLogFile | Should -BeTrue
        }
    }

    Context 'Failure handling and LatestAppliedSettings.txt persistence' {
        It 'Exits non-zero without persisting LatestAppliedSettings.txt when task is not found' {
            Mock Get-ScheduledTask { return $null }
            Mock schtasks {
                $global:LASTEXITCODE = 1
                return $null
            }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript 2>$null

            $LASTEXITCODE | Should -Be 1
            Should -Invoke Set-ScheduledTask -Times 0
            Test-Path -Path $script:ExpectedLogFile | Should -BeFalse
        }

        It 'Exits non-zero and preserves prior LatestAppliedSettings.txt when Set-ScheduledTask fails' {
            $logDir = Split-Path -Path $script:ExpectedLogFile -Parent
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
            Set-Content -Path $script:ExpectedLogFile -Value 'PREVIOUS_VALID_SETTINGS' -NoNewline

            Mock Get-ScheduledTask {
                param($TaskPath, $TaskName)
                if ($TaskPath -eq '\WAU\' -and $TaskName -eq 'Winget-AutoUpdate') {
                    return [PSCustomObject]@{
                        TaskPath = '\WAU\'
                        TaskName = 'Winget-AutoUpdate'
                        Triggers = @()
                    }
                }
                return $null
            }
            Mock Set-ScheduledTask { throw 'Simulated Set-ScheduledTask failure' }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript 2>$null

            $LASTEXITCODE | Should -Be 1
            Get-Content -Path $script:ExpectedLogFile -Raw | Should -Be 'PREVIOUS_VALID_SETTINGS'
        }

        It 'Exits non-zero without writing LatestAppliedSettings.txt on non-terminating Set-ScheduledTask error' {
            Mock Get-ScheduledTask {
                param($TaskPath, $TaskName)
                if ($TaskPath -eq '\WAU\' -and $TaskName -eq 'Winget-AutoUpdate') {
                    return [PSCustomObject]@{
                        TaskPath = '\WAU\'
                        TaskName = 'Winget-AutoUpdate'
                        Triggers = @()
                    }
                }
                return $null
            }
            Mock Set-ScheduledTask { Write-Error 'Simulated access denied' }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript 2>$null

            $LASTEXITCODE | Should -Be 1
            Test-Path -Path $script:ExpectedLogFile | Should -BeFalse
        }
    }

    Context 'When GPO management is not detected' {
        It 'Exits 0 without querying tasks or writing logs' {
            Mock Get-ItemProperty { return $null }
            Mock Get-ScheduledTask { throw 'Should not be called' }

            $global:LASTEXITCODE = $null
            & $script:PolicyScript

            $LASTEXITCODE | Should -Be 0
            Should -Invoke Get-ScheduledTask -Times 0
            Test-Path -Path $script:ExpectedLogFile | Should -BeFalse
        }
    }
}
