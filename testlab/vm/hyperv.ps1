# The parts of testlab.sh that need Hyper-V. Runs as admin in its own hidden window, so it writes its output to
# hyperv.log for testlab.sh to show.
param(
    [Parameter(Mandatory)][ValidateSet("up", "destroy")][string]$Action,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$Dir,
    [Parameter(Mandatory)][int]$MemoryMB,
    [Parameter(Mandatory)][int]$Cpus,
    [Parameter(Mandatory)][int]$DiskGB
)

$ErrorActionPreference = "Stop"

# Named when we used Vagrant. Renaming it would mean moving its IP address and NAT on existing machines
$switch = "VagrantSwitch"
$gateway = "192.168.57.1"
$subnet = "192.168.57.0/24"

$disk = Join-Path $Dir "disk.vhdx"

function Log($message) {
    $message | Out-File -Append -Encoding ascii (Join-Path $Dir "hyperv.log")
}

function Confirm-Network {
    if (-not (Get-VMSwitch | Where-Object Name -eq $switch)) {
        Log "Creating the $switch switch"
        New-VMSwitch -SwitchName $switch -SwitchType Internal | Out-Null
    }
    if (-not (Get-NetIPAddress | Where-Object IPAddress -eq $gateway)) {
        Log "Giving Windows the address $gateway"
        New-NetIPAddress -IPAddress $gateway -PrefixLength 24 -InterfaceAlias "vEthernet ($switch)" | Out-Null
    }
    if (-not (Get-NetNat | Where-Object InternalIPInterfaceAddressPrefix -eq $subnet)) {
        Log "Creating NAT for $subnet"
        New-NetNat -Name "VagrantNetwork" -InternalIPInterfaceAddressPrefix $subnet | Out-Null
    }
}

function New-Testlab {
    Log "Creating the $Name VM"
    if ((Get-VHD $disk).Size -lt $DiskGB * 1GB) { Resize-VHD $disk -SizeBytes ($DiskGB * 1GB) }
    New-VM -Name $Name -Generation 2 -MemoryStartupBytes ($MemoryMB * 1MB) -VHDPath $disk -SwitchName $switch -Path $Dir | Out-Null
    try {
        Set-VM $Name -ProcessorCount $Cpus -StaticMemory -CheckpointType Disabled `
            -AutomaticStartAction Nothing -AutomaticStopAction ShutDown
        Set-VMFirmware $Name -SecureBootTemplate MicrosoftUEFICertificateAuthority
        Add-VMDvdDrive $Name -Path (Join-Path $Dir "seed.iso")
    }
    catch {
        # so that the next run doesn't start a half-configured VM
        Remove-VM $Name -Force
        throw
    }
}

try {
    $vm = Get-VM | Where-Object Name -eq $Name

    if ($Action -eq "up") {
        if ($vm) {
            $current = ($vm | Get-VMHardDiskDrive).Path
            if ($current -ne $disk) {
                throw "There's already a $Name VM, with its disk at $current. If TESTLAB_DIR has changed, set it back. If the VM is from when we used Vagrant, run destroy to delete it, then up again"
            }
            if ((Get-Item $disk).CreationTime -gt $vm.CreationTime) {
                throw "The $Name VM's disk has been replaced since it was made. Run destroy to delete it, then up again"
            }
        }
        Confirm-Network
        if (-not $vm) { New-Testlab }
        # It may still be finishing shutting down
        for ($i = 0; $i -lt 30 -and (Get-VM $Name).State -ne "Off"; $i++) { Start-Sleep 1 }
        Log "Starting the $Name VM"
        Start-VM $Name
    }
    elseif ($vm) {
        $disks = ($vm | Get-VMHardDiskDrive).Path
        if ($vm.State -ne "Off") { Stop-VM $Name -TurnOff -Force }
        Remove-VM $Name -Force
        $disks | Where-Object { $_ -and (Test-Path $_) } | Remove-Item
        Log "Deleted the $Name VM"
    }
    else {
        Log "There's no $Name VM"
    }
}
catch {
    Log "$_"
    exit 1
}
