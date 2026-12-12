#requires -modules @{ ModuleName = "Pester"; ModuleVersion = "6.3.0"; MaximumVersion = "6.999" }

BeforeAll {
    . "$PSScriptRoot/Helpers/TestTools.ps1"

    $script:moduleToTest = Initialize-TestEnvironment
    $script:planner = Join-Path $PSScriptRoot '../.github/actions/plan-merged-release/plan-merged-release.ps1'
}

Describe 'Candidate manifest and archive identity' {
    BeforeEach {
        $script:output = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N'))
        $script:modulePath = Join-Path $output 'CandidateSample'
        $null = New-Item -Path $modulePath -ItemType Directory -Force
        $script:manifestPath = Join-Path $modulePath 'CandidateSample.psd1'

        Set-Content $manifestPath @'
@{
    RootModule        = 'CandidateSample.psm1'
    ModuleVersion     = '0.3.0'
    GUID              = '709414af-5850-4148-bb7b-7cf7b68c2f31'
    FunctionsToExport = '*'
    PrivateData       = @{
        PSData = @{
            Prerelease   = 'alpha0001'
            ReleaseNotes = 'Candidate notes'
        }
    }
}
'@

        Set-Content (Join-Path $modulePath 'CandidateSample.psm1') 'function Get-CandidateSample { "candidate" }'
        $script:packagePath = New-AtlassianPSModulePackage -BuildOutputPath $output -ModuleName CandidateSample
    }

    It 'verifies the exact alpha in the built and packaged manifests' {
        $result = Test-AtlassianPSModulePackage -BuildOutputPath $output -ModuleName CandidateSample -ExpectedVersion 0.3.0-alpha0001 -RequireReleaseNotes

        $result.Version | Should -Be ([Version]'0.3.0')
        $result.FullVersion | Should -BeExactly '0.3.0-alpha0001'
    }

    It 'rejects a numeric version, other candidate, beta, or stable expectation' -ForEach @(
        @{ Expected = '0.3.0' }
        @{ Expected = '0.3.0-alpha0002' }
        @{ Expected = '0.3.0-beta0001' }
        @{ Expected = '0.4.0-alpha0001' }
    ) {
        { Test-AtlassianPSModulePackage -BuildOutputPath $output -ModuleName CandidateSample -ExpectedVersion $Expected } |
            Should -Throw -ExpectedMessage '*does not match expected*'
    }

    It 'rejects a same-numeric archive with a different prerelease label' {
        $null = Set-AtlassianPSModuleManifestVersion -BuiltManifestPath $manifestPath -ModuleName CandidateSample -VersionToPublish 0.3.0-beta0001

        { Test-AtlassianPSModulePackage -BuildOutputPath $output -ModuleName CandidateSample } |
            Should -Throw -ExpectedMessage '*prerelease label*'
    }

    It 'rejects archive release notes that differ from the built directory' {
        $null = Set-AtlassianPSModuleManifestVersion -BuiltManifestPath $manifestPath -ModuleName CandidateSample -VersionToPublish 0.3.0-alpha0001 -ReleaseNotes 'Changed notes'

        { Test-AtlassianPSModulePackage -BuildOutputPath $output -ModuleName CandidateSample } |
            Should -Throw -ExpectedMessage '*release notes do not match*'
    }

    It 'loads an archive in a fresh process and checks the full version and loaded path' {
        $helper = Join-Path $PSScriptRoot '../AtlassianPS.Standards/Private/Install-ModuleCandidate.ps1'
        $consumer = Join-Path $TestDrive 'consume.ps1'
        Set-Content $consumer @'
param($Helper, $Package, $Destination)

$ErrorActionPreference = 'Stop'

. $Helper

$result = Install-ModuleCandidate `
    -ModuleName CandidateSample `
    -RequiredVersion 0.3.0-alpha0001 `
    -DestinationPath $Destination `
    -PackagePath $Package

if ($result.FullVersion -cne '0.3.0-alpha0001' -or (Get-Module CandidateSample).Path -cne $result.ModulePath) {
    throw 'Wrong loaded candidate.'
}

if ((Get-CandidateSample) -cne 'candidate') { throw 'Wrong candidate implementation.' }

'candidate acquired'
'@
        $shell = (Get-Process -Id $PID).Path

        $result = & $shell -NoLogo -NonInteractive -NoProfile -File $consumer $helper $packagePath (Join-Path $TestDrive 'installed') 2>&1

        $LASTEXITCODE | Should -Be 0 -Because ($result -join "`n")
        $result | Should -Contain 'candidate acquired'
    }

    It 'rejects archived code that differs from the tested built directory' {
        Set-Content (Join-Path $modulePath 'CandidateSample.psm1') 'function Get-CandidateSample { "changed" }'

        { Test-AtlassianPSModulePackage -BuildOutputPath $output -ModuleName CandidateSample } |
            Should -Throw -ExpectedMessage '*Packaged file*differs*'
    }

    It 'rejects an archive with files outside the module directory' {
        $strayPath = Join-Path $TestDrive 'stray.txt'
        Set-Content $strayPath 'not part of the module'
        Compress-Archive -LiteralPath $strayPath -DestinationPath $packagePath -Update

        { Test-AtlassianPSModulePackage -BuildOutputPath $output -ModuleName CandidateSample } |
            Should -Throw -ExpectedMessage '*file count differs*'
    }
}

Describe 'Candidate planning' {
    BeforeEach {
        $script:savedEnvironment = @{}

        $environmentNames = @(
            'GITHUB_REPOSITORY'
            'GITHUB_OUTPUT'
            'RELEASE_IMPACT'
            'RELEASE_CHANNEL'
            'MAJOR_AUTHORIZATION'
            'COMMIT_SHA'
            'ATLAS_TEST_CANDIDATE_TAGS'
            'ATLAS_TEST_GALLERY_VERSION'
        )

        foreach ($name in $environmentNames) {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
        }

        $env:GITHUB_REPOSITORY = 'AtlassianPS/CandidateSample'
        $env:GITHUB_OUTPUT = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N') + '.txt')
        $env:RELEASE_IMPACT = 'minor'
        $env:RELEASE_CHANNEL = 'alpha'
        $env:MAJOR_AUTHORIZATION = ''
        $env:ATLAS_TEST_CANDIDATE_TAGS = 'v0.2.0;v0.3.0-alpha0001;v0.3.0-alpha0002'

        function git {
            if ($args[0] -eq 'tag') {
                $env:ATLAS_TEST_CANDIDATE_TAGS -split ';'
                return
            }

            if ($args[0] -eq 'show-ref') {
                $global:LASTEXITCODE = 1
                return
            }

            throw "Unexpected git invocation: $args"
        }

        function gh { throw "Candidate planning must not generate merged-PR fragments: $args" }

        Mock Find-Module { @() }
    }

    AfterEach {
        foreach ($name in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name])
        }
    }

    It 'increments the alpha sequence independently of the numeric base' {
        & $planner

        Get-Content $env:GITHUB_OUTPUT -Raw | Should -Match 'release_tag=v0.3.0-alpha0003'
    }

    It 'starts beta at 0001 and stable retains the same numeric base' {
        $env:RELEASE_CHANNEL = 'beta'
        & $planner

        Get-Content $env:GITHUB_OUTPUT -Raw | Should -Match 'release_tag=v0.3.0-beta0001'

        $env:RELEASE_CHANNEL = 'stable'
        & $planner

        Get-Content $env:GITHUB_OUTPUT | Should -Contain 'release_tag=v0.3.0'
    }

    It 'skips Gallery candidates published without a Git tag by temporary tooling' {
        Mock Find-Module {
            [PSCustomObject]@{ Version = '0.2.11-beta0001' }
            [PSCustomObject]@{ Version = '0.3.0-alpha0005' }
        }

        & $planner

        Get-Content $env:GITHUB_OUTPUT -Raw | Should -Match 'release_tag=v0.3.0-alpha0006'
        Should -Invoke Find-Module -Times 1 -Exactly -ParameterFilter { $AllVersions -and $AllowPrerelease -and $Repository -eq 'PSGallery' }
    }

    It 'plans a stable fix below a published candidate' {
        $env:RELEASE_CHANNEL = 'stable'
        $env:RELEASE_IMPACT = 'patch'
        Mock Find-Module {
            [PSCustomObject]@{ Version = '0.2.0' }
            [PSCustomObject]@{ Version = '0.3.0-alpha0002' }
        }

        & $planner

        Get-Content $env:GITHUB_OUTPUT | Should -Contain 'release_tag=v0.2.1'
    }

    It 'stops a <Impact> plan at or below the latest stable Gallery version <GalleryVersion>' -ForEach @(
        @{ Impact = 'patch'; GalleryVersion = '0.2.1'; Shown = '0.2.1' }
        @{ Impact = 'patch'; GalleryVersion = '0.2.1.5'; Shown = '0.2.1' }
        @{ Impact = 'minor'; GalleryVersion = '0.3'; Shown = '0.3.0' }
        @{ Impact = 'minor'; GalleryVersion = '0.4.0'; Shown = '0.4.0' }
    ) {
        $env:RELEASE_CHANNEL = 'stable'
        $env:RELEASE_IMPACT = $Impact
        $env:ATLAS_TEST_GALLERY_VERSION = $GalleryVersion
        Mock Find-Module { [PSCustomObject]@{ Version = $env:ATLAS_TEST_GALLERY_VERSION } }

        { & $planner } | Should -Throw -ExpectedMessage "*not above PSGallery's latest release '$Shown'*"
    }

    It 'does not allow alpha after a beta at the same base' {
        $env:ATLAS_TEST_CANDIDATE_TAGS += ';v0.3.0-beta0001'

        { & $planner } | Should -Throw -ExpectedMessage '*already has beta*'
    }

    It 'requires repository and major authorization for a major-base candidate' {
        $env:RELEASE_IMPACT = 'major'

        { & $planner } | Should -Throw -ExpectedMessage '*AtlassianPS/CandidateSample v1*'

        $env:MAJOR_AUTHORIZATION = 'AtlassianPS/Other v1'

        { & $planner } | Should -Throw -ExpectedMessage '*fresh human authorization*'

        $env:MAJOR_AUTHORIZATION = 'AtlassianPS/CandidateSample v1'
        & $planner

        Get-Content $env:GITHUB_OUTPUT -Raw | Should -Match 'release_tag=v1.0.0-alpha0001'
    }

    It 'requires the same authorization for a manual stable major' {
        $env:RELEASE_CHANNEL = 'stable'
        $env:RELEASE_IMPACT = 'major'

        { & $planner } | Should -Throw -ExpectedMessage '*AtlassianPS/CandidateSample v1*'

        $env:MAJOR_AUTHORIZATION = 'AtlassianPS/CandidateSample v1'
        & $planner

        Get-Content $env:GITHUB_OUTPUT | Should -Contain 'release_tag=v1.0.0'
    }

    It 'stops a release:major merge at planning even when an authorization value is present' {
        $env:RELEASE_CHANNEL = ''
        $env:RELEASE_IMPACT = ''
        $env:COMMIT_SHA = 'abc123'
        $env:MAJOR_AUTHORIZATION = 'AtlassianPS/CandidateSample v1'

        function git {
            if ($args[0] -eq 'tag') { 'v0.2.0'; return }
            if ($args[0] -eq 'rev-list') { 'abc123'; return }

            throw "Unexpected git invocation: $args"
        }

        function gh {
            if ($args -like 'repos/*/commits/*/pulls') {
                '[{"number":45,"title":"Remove a parameter","user":{"login":"tester"},"merged_at":"2026-01-01T00:00:00Z"}]'
                return
            }

            if ($args -like 'repos/*/issues/*/labels') {
                'release:major'
                'changelog:breaking'
                return
            }

            throw "Unexpected gh invocation: $args"
        }

        Push-Location $TestDrive
        try {
            { & $planner } | Should -Throw -ExpectedMessage '*fresh human authorization*'
        }
        finally {
            Pop-Location
        }
    }
}

Describe 'Prerelease branch source' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        $workflow = Get-Content (Join-Path $root '.github/workflows/module_release.yml') -Raw
        $sourceStep = [Regex]::Match($workflow, '(?ms)- name: Resolve prerelease source.*?run: \|\r?\n(?<code>(?:(?: {10}[^\r\n]*)?\r?\n)+)')
        $sourceStep.Success | Should -BeTrue
        $script:resolveSource = [ScriptBlock]::Create(($sourceStep.Groups['code'].Value -replace '(?m)^ {10}', ''))

        $script:defaultCommit = git -C $root rev-parse HEAD
        $script:repository = Join-Path $TestDrive 'source-repository'
        $null = git init --quiet $repository
        $null = git -C $repository symbolic-ref HEAD refs/heads/unavailable-workflow-branch
        $null = git -C $repository fetch --quiet --depth=1 --no-tags $root "${defaultCommit}:refs/heads/master" "${defaultCommit}:refs/remotes/origin/feature/shared-sessions"
        if ($LASTEXITCODE -ne 0) { throw 'Could not fetch the prerelease source fixture.' }
    }

    BeforeEach {
        $script:savedEnvironment = @{}

        foreach ($name in @('PRERELEASE_BRANCH', 'RELEASE_CHANNEL', 'GITHUB_OUTPUT')) {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
        }

        $env:RELEASE_CHANNEL = 'alpha'
        $env:PRERELEASE_BRANCH = 'feature/shared-sessions'
        $env:GITHUB_OUTPUT = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N') + '.txt')

        Push-Location $repository
        $null = git symbolic-ref HEAD refs/heads/unavailable-workflow-branch
    }

    AfterEach {
        Pop-Location

        foreach ($name in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name])
        }
    }

    It 'resolves the requested branch independently of the checkout HEAD' -ForEach @(
        @{ Channel = 'alpha' }
        @{ Channel = 'beta' }
    ) {
        $env:RELEASE_CHANNEL = $Channel
        & $resolveSource

        Get-Content $env:GITHUB_OUTPUT | Should -Contain "source_commit=$defaultCommit"

        $null = git rev-parse --verify --quiet HEAD
        $LASTEXITCODE | Should -Be 1
    }

    It 'defaults to the checked-out master commit when no source branch is supplied' {
        $null = git symbolic-ref HEAD refs/heads/master
        $env:PRERELEASE_BRANCH = ''
        & $resolveSource

        Get-Content $env:GITHUB_OUTPUT | Should -Contain "source_commit=$defaultCommit"
    }

    It 'rejects a source branch for stable releases' {
        $env:RELEASE_CHANNEL = 'stable'

        { & $resolveSource } | Should -Throw -ExpectedMessage '*requires the alpha or beta channel*'
        Test-Path $env:GITHUB_OUTPUT | Should -BeFalse
    }

    It 'rejects missing branches and tag names without falling back to master' -ForEach @(
        @{ Branch = 'missing-branch' }
        @{ Branch = 'v0.3.0-alpha0001' }
    ) {
        $null = git update-ref refs/tags/v0.3.0-alpha0001 $defaultCommit
        $env:PRERELEASE_BRANCH = $Branch

        { & $resolveSource } | Should -Throw -ExpectedMessage '*Unable to resolve prerelease branch*'
        Test-Path $env:GITHUB_OUTPUT | Should -BeFalse
    }

    It 'rejects malformed branch names' {
        $env:PRERELEASE_BRANCH = '../master'

        { & $resolveSource } | Should -Throw -ExpectedMessage '*Invalid prerelease branch name*'
    }

    It 'uses the resolved commit in every candidate checkout, ledger, and tag target' {
        $ci = Get-Content (Join-Path $root '.github/workflows/module_ci.yml') -Raw

        foreach ($job in @('build', 'test_windows_ps5', 'test_pwsh', 'smoke_tests')) {
            $ci | Should -Match "(?ms)^  ${job}:.*?steps:\s+- uses: actions/checkout@[^\r\n]+\r?\n\s+with:\s+ref: \$\{\{ inputs.source-commit \}\}"
        }

        $ci | Should -Match 'SOURCE_COMMIT: \$\{\{ inputs.source-commit \|\| github.sha \}\}'
        $workflow | Should -Match 'source-commit: \$\{\{ needs.prepare.outputs.source-commit \}\}'
        $workflow | Should -Match 'RELEASE_COMMIT: \$\{\{ github.event.workflow_run.head_sha \|\| needs.prepare.outputs.source-commit \}\}'
    }

    It 'keeps the CI workflow implementation out of the workspace while repository lint and tests scan it' {
        $ci = Get-Content (Join-Path $root '.github/workflows/module_ci.yml') -Raw
        $jobs = [Regex]::Matches($ci, '(?ms)^  (?<name>build|test_windows_ps5|test_pwsh|smoke_tests):.*?(?=^  \w+:|\z)')

        $jobs.Count | Should -Be 4
        foreach ($job in $jobs) {
            $name = $job.Groups['name'].Value
            $steps = $job.Value
            $moveOut = $steps.IndexOf('Move-Item -LiteralPath ./.ci-workflow -Destination "$env:RUNNER_TEMP/ci-workflow"')
            $restore = [Regex]::Match($steps, '(?ms)- name: Restore CI workflow implementation\r?\n\s+if: always\(\)\r?\n.*?Move-Item -LiteralPath "\$env:RUNNER_TEMP/ci-workflow" -Destination \./\.ci-workflow\r?$')
            $scans = [Regex]::Matches($steps, 'Invoke-Build -Task (?:Lint|Clean, TestPublish|Test|TestIntegration)\b')

            $steps | Should -Match 'repository: \$\{\{ job\.workflow_repository \}\}\s+ref: \$\{\{ job\.workflow_sha \}\}\s+path: \.ci-workflow' -Because $name
            $moveOut | Should -BeGreaterThan -1 -Because $name
            $restore.Success | Should -BeTrue -Because $name
            $scans.Count | Should -BeGreaterThan 0 -Because $name
            foreach ($scan in $scans) {
                $scan.Index | Should -BeGreaterThan $moveOut -Because $name
                $scan.Index | Should -BeLessThan $restore.Index -Because $name
            }
            foreach ($use in [Regex]::Matches($steps, '\./\.ci-workflow/')) {
                ($use.Index -lt $moveOut -or $use.Index -gt $restore.Index) | Should -BeTrue -Because "$name uses the implementation only while it is in the workspace"
            }
        }
    }

    It 'gives every test job the candidate changelog that the stamped manifest version comes from' {
        $ci = Get-Content (Join-Path $root '.github/workflows/module_ci.yml') -Raw
        $build = [Regex]::Match($ci, '(?ms)^  build:.*?^  test_windows_ps5:').Value
        $ps5 = [Regex]::Match($ci, '(?ms)^  test_windows_ps5:.*?^  test_pwsh:').Value
        $pwsh = [Regex]::Match($ci, '(?ms)^  test_pwsh:.*?^  smoke_tests:').Value
        $restoreBeforeTests = '(?ms)Copy-Item -LiteralPath \./Release/candidate-changelog\.md -Destination \./CHANGELOG\.md -Force.*?Invoke-Build -Task Test'

        $build | Should -Match 'Copy-Item -LiteralPath \./CHANGELOG\.md -Destination \./Release/candidate-changelog\.md'
        $ps5 | Should -Match $restoreBeforeTests
        $pwsh | Should -Match $restoreBeforeTests
    }
}

Describe 'Publish preflight' {
    BeforeAll {
        $root = Split-Path $PSScriptRoot -Parent
        $workflow = Get-Content (Join-Path $root '.github/workflows/module_release.yml') -Raw
        $body = [Regex]::Match($workflow, '(?ms)- name: Resolve prepared release.*?run: \|\r?\n(?<body>.*?)\r?\n\s*- name: Download tested release candidate').Groups['body'].Value
        $script:preflight = Join-Path $TestDrive 'preflight.ps1'
        ($body -split '\r?\n' | ForEach-Object { $_ -replace '^ {10}', '' }) -join "`n" | Set-Content $preflight
    }

    BeforeEach {
        $script:savedEnvironment = @{}
        foreach ($name in 'MODULE_NAME', 'PLANNED_CANDIDATE', 'PREPARED_COMMIT_MESSAGE', 'GITHUB_OUTPUT', 'ATLAS_TEST_GALLERY_VERSIONS') {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name)
        }

        $env:MODULE_NAME = 'CandidateSample'
        $env:GITHUB_OUTPUT = Join-Path $TestDrive ([Guid]::NewGuid().ToString('N') + '.txt')
        $env:ATLAS_TEST_GALLERY_VERSIONS = $Gallery
        if ($Tag.Contains('-')) {
            $env:PLANNED_CANDIDATE = $Tag
            $env:PREPARED_COMMIT_MESSAGE = ''
        }
        else {
            $env:PLANNED_CANDIDATE = ''
            $env:PREPARED_COMMIT_MESSAGE = "Prepare $Tag release"
        }

        Mock Find-Module { $env:ATLAS_TEST_GALLERY_VERSIONS -split ';' | ForEach-Object { [PSCustomObject]@{ Version = $_ } } }
    }

    AfterEach {
        foreach ($name in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name])
        }
    }

    It 'accepts <Tag> after <Gallery>' -ForEach @(
        @{ Tag = 'v0.2.11'; Gallery = '0.2.10;0.3.0-alpha0002'; Published = 'False' }
        @{ Tag = 'v0.2.11'; Gallery = '0.2.10;0.2.11'; Published = 'True' }
        @{ Tag = 'v0.3.0'; Gallery = '0.2.10;0.3.0-beta0002'; Published = 'False' }
        @{ Tag = 'v0.2.11-alpha0001'; Gallery = '0.2.10;0.3.0-alpha0002'; Published = 'False' }
        @{ Tag = 'v0.3.0-alpha0003'; Gallery = '0.2.10;0.3.0-alpha0003'; Published = 'True' }
    ) {
        & $preflight

        Get-Content $env:GITHUB_OUTPUT | Should -Be @("release_tag=$Tag", "already_published=$Published")
    }

    It 'rejects <Tag> after <Gallery>' -ForEach @(
        @{ Tag = 'v0.2.11'; Gallery = '0.2.10;0.2.12' }
        @{ Tag = 'v0.3.0-alpha0003'; Gallery = '0.2.10;0.3.0' }
        @{ Tag = 'v0.3.0-alpha0003'; Gallery = '0.2.10;0.3.0-beta0001' }
        @{ Tag = 'v0.3.0-alpha0003'; Gallery = '0.2.10;0.4.0' }
    ) {
        { & $preflight } | Should -Throw -ExpectedMessage '*supersedes*'
    }
}
