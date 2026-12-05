#region Configuration
# The lowest Pester release the test commands accept; they accept every later release of that major version.
# Renovate raises it when it updates Pester to a new major version.
$script:MinimumPesterVersion = [Version]'6.2.0'
#endregion Configuration

$privateFunctions = @(
    Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Private/*.ps1') -ErrorAction SilentlyContinue |
        Sort-Object -Property Name
)
$publicFunctions = @(
    Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Public/*.ps1') -ErrorAction SilentlyContinue |
        Sort-Object -Property Name
)

foreach ($file in @($privateFunctions + $publicFunctions)) {
    try {
        . $file.FullName
    }
    catch {
        $exception = ([System.ArgumentException]"Function not found")
        $errorId = "Load.Function"
        $errorCategory = 'ObjectNotFound'
        $errorTarget = $file
        $errorItem = New-Object -TypeName System.Management.Automation.ErrorRecord $exception, $errorId, $errorCategory, $errorTarget
        $errorItem.ErrorDetails = "Failed to import function $($file.BaseName)"
        throw $errorItem
    }
}

Export-ModuleMember -Function $publicFunctions.BaseName
