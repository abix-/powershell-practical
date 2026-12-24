<#
.SYNOPSIS
Checks Windows playback devices and network health without playing or recording audio.
.PARAMETER Samples
Number of one-second performance samples.
.PARAMETER CheckNetwork
Send echo requests to the default gateway and Cloudflare's public resolver.
.PARAMETER SetRealtekDefaults
Set available Realtek speakers and microphone as defaults for all roles.
.EXAMPLE
pwsh -NoProfile -File ./tools/Test-WindowsAudioPlayback.ps1 -Samples 10
#>
[CmdletBinding()]
param([ValidateRange(2,120)][int]$Samples = 10, [switch]$CheckNetwork, [switch]$SetRealtekDefaults)

$ErrorActionPreference = 'Stop'
Get-Date
Get-StartApps | Where-Object Name -match 'Realtek|Voice Recorder|Sound Recorder|Audacity|Nahimic' | Format-Table Name,AppID
Import-Module Appx -UseWindowsPowerShell -WarningAction SilentlyContinue
Get-AppxPackage '*Realtek*' | Format-Table Name,Version,Status
Get-Service -Name 'RtkAudio*' -ErrorAction SilentlyContinue | Format-Table Name,Status
Get-Process -Name 'audacity','Rtk*','Realtek*' -ErrorAction SilentlyContinue | Format-Table Name,Responding
Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' |
    Get-ItemProperty | Where-Object DisplayName -match '^Audacity' | Format-Table DisplayName,InstallLocation
Get-CimInstance Win32_ComputerSystem | Select-Object Manufacturer,Model | Format-Table
Get-CimInstance Win32_OperatingSystem | Select-Object Caption,LastBootUpTime | Format-Table
$services = Get-Service Audiosrv,AudioEndpointBuilder
$services | Format-Table Name,Status
Get-Service -Name bthserv,BluetoothUserService*,BTAGService | Format-Table Name,Status,StartType
Get-CimInstance Win32_PnPEntity -Filter "DeviceID LIKE 'PCI%DEV_1539%'" |
    Format-Table Name,Status,ConfigManagerErrorCode
$devices = Get-CimInstance Win32_PnPEntity -Filter "PNPClass='AudioEndpoint' OR PNPClass='MEDIA'"
$devices | Format-Table Name,Status,ConfigManagerErrorCode
Get-CimInstance Win32_BaseBoard | Format-Table Manufacturer,Product
Get-CimInstance Win32_PnPEntity -Filter "Name LIKE '%High Definition Audio Controller%' OR Name LIKE '%Realtek%Audio%'" |
    Format-Table Name,Present,Status,ConfigManagerErrorCode,Service
Get-CimInstance Win32_PnPSignedDriver -Filter "DeviceName LIKE '%Realtek%Audio%' OR DeviceName LIKE '%Omni%'" |
    Format-Table DeviceName,DriverProviderName,DriverVersion,InfName
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PlaybackTest {
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Enumerator {
        void EnumAudioEndpoints(int flow, int mask, out IntPtr collection);
        void GetDefaultAudioEndpoint(int flow, int role, out Endpoint device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Endpoint {
        void Activate(ref Guid iid, int context, IntPtr args, [MarshalAs(UnmanagedType.IUnknown)] out object instance);
        void OpenPropertyStore();
        void GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    }
    [ComImport, Guid("F8679F50-850A-41CF-9C72-430F290290C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Policy {
        void GetMixFormat();
        void GetDeviceFormat();
        void ResetDeviceFormat();
        void SetDeviceFormat();
        void GetProcessingPeriod();
        void SetProcessingPeriod();
        void GetShareMode();
        void SetShareMode();
        void GetPropertyValue();
        void SetPropertyValue();
        void SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
    }
    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Level {
        void RegisterControlChangeNotify();
        void UnregisterControlChangeNotify();
        void GetChannelCount(out uint channels);
        void SetMasterVolumeLevel();
        void SetMasterVolumeLevelScalar();
        void GetMasterVolumeLevel(out float db);
        void GetMasterVolumeLevelScalar(out float scalar);
        void SetChannelVolumeLevel();
        void SetChannelVolumeLevelScalar();
        void GetChannelVolumeLevel();
        void GetChannelVolumeLevelScalar();
        void SetMute();
        void GetMute(out int muted);
    }
    [ComImport, Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Meter { void GetPeakValue(out float peak); }
    [ComImport, Guid("2A07407E-6497-4A18-9787-32F79BD0D98F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Topology {
        void GetConnectorCount(out uint count);
        void GetConnector(uint index, out Connector connector);
    }
    [ComImport, Guid("9C2C4058-23F5-41DE-877A-DF3AF236A09E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Connector {
        void GetTypeValue(); void GetDataFlow(); void ConnectTo(); void Disconnect(); void IsConnected();
        void GetConnectedTo(out Connector other);
    }
    [ComImport, Guid("AE2DE0E4-5BCA-4F2D-AA46-5D13F8FDB3A9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Part {
        void GetName(); void GetLocalId(); void GetGlobalId(); void GetPartType(); void GetSubType();
        void GetControlInterfaceCount(); void GetControlInterface(); void EnumPartsIncoming();
        void EnumPartsOutgoing(); void GetTopologyObject();
        void Activate(int context, ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object result);
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Jack { public uint channels,color,connection,location,general,port,connected; }
    [ComImport, Guid("4509F757-2D46-4637-8E62-CE7DB944F57B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface Jacks {
        void GetJackCount(out uint count);
        void GetJackDescription(uint index, out Jack jack);
    }
    public static class Output {
        public static void InspectJack(int flow) {
            var type = Type.GetTypeFromCLSID(new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E"));
            var enumerator = (Enumerator)Activator.CreateInstance(type);
            enumerator.GetDefaultAudioEndpoint(flow,1,out Endpoint device);
            Guid topology = typeof(Topology).GUID, jacks = typeof(Jacks).GUID;
            device.Activate(ref topology,23,IntPtr.Zero,out object t);
            ((Topology)t).GetConnector(0,out Connector c);
            c.GetConnectedTo(out Connector other);
            ((Part)other).Activate(23,ref jacks,out object result);
            ((Jacks)result).GetJackCount(out uint count);
            for(uint i=0;i<count;i++) {
                ((Jacks)result).GetJackDescription(i,out Jack jack);
                Console.WriteLine($"Jack flow={flow} location={jack.location} color={jack.color:X6} connected={jack.connected} type={jack.connection}");
            }
        }
        public static string CheckInput(int seconds) {
            var type = Type.GetTypeFromCLSID(new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E"));
            var enumerator = (Enumerator)Activator.CreateInstance(type);
            enumerator.GetDefaultAudioEndpoint(1,1,out Endpoint mic);
            Guid volume = typeof(Level).GUID, meter = typeof(Meter).GUID;
            mic.Activate(ref volume,23,IntPtr.Zero,out object v);
            ((Level)v).GetMute(out int muted);
            ((Level)v).GetMasterVolumeLevelScalar(out float scalar);
            ((Level)v).GetMasterVolumeLevel(out float db);
            mic.Activate(ref meter,23,IntPtr.Zero,out object m);
            float max = 0;
            int high = 0;
            for(int i=0;i<seconds*40;i++) {
                ((Meter)m).GetPeakValue(out float peak);
                max = Math.Max(max,peak);
                if(peak>=0.99) high++;
                System.Threading.Thread.Sleep(25);
            }
            return $"Input level {scalar:P0}, {db:F1} dB, muted {muted!=0}, meter peak {max:P2}, near-full readings {high}/{seconds*40}";
        }
        public static void SelectDevice(string id) {
            var type = Type.GetTypeFromCLSID(new Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9"));
            var policy = (Policy)Activator.CreateInstance(type);
            for (int role=0; role<3; role++) policy.SetDefaultEndpoint(id,role);
        }
        public static string DefaultId(int flow, int role) {
            var type = Type.GetTypeFromCLSID(new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E"));
            var enumerator = (Enumerator)Activator.CreateInstance(type);
            enumerator.GetDefaultAudioEndpoint(flow, role, out Endpoint device);
            device.GetId(out string id);
            return id;
        }
    }
}
'@
foreach ($flow in 0,1) {
    $target = $null
    if ($SetRealtekDefaults) {
        $pattern = @('^Speakers ','^(Microphone|FrontMic) ')[$flow]
        $matchesAvailable = @($devices | Where-Object {
            $_.PNPClass -eq 'AudioEndpoint' -and $_.Status -eq 'OK' -and
            $_.Name -match $pattern -and $_.Name.EndsWith('(Realtek(R) Audio)')
        })
        if ($matchesAvailable.Count -eq 1) {
            $target = $matchesAvailable[0].DeviceID.Split('\')[-1]
            [PlaybackTest.Output]::SelectDevice($target)
        } else { Write-Warning "Expected one available Realtek endpoint for flow $flow. Leaving defaults unchanged." }
    }
foreach ($role in 0,1,2) {
    $id = [PlaybackTest.Output]::DefaultId($flow,$role)
    if ($target -and $id -ne $target) { throw "Default selection failed for role $role." }
    $name = ($devices | Where-Object DeviceID -eq "SWD\MMDEVAPI\$id").Name
    [pscustomobject]@{Role=@('System','Media','Calls')[$role];DefaultDevice=$name} | Format-List
}
}
$capture = $id.Split('.')[-1]
$properties = Get-ItemProperty -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture\$capture\Properties"
$format = $properties.'{f19f064d-082c-4e27-bc73-6882a1bb8e4c},0'
if ($format.Length -ge 24) {
    "Recording format $([BitConverter]::ToUInt16($format,10)) channels, $([BitConverter]::ToUInt32($format,12)) Hz, $([BitConverter]::ToUInt16($format,22)) bits"
}
foreach ($direction in 1,0) {
    try { [PlaybackTest.Output]::InspectJack($direction) } catch { Write-Warning $_.Exception.Message }
}
[PlaybackTest.Output]::CheckInput($Samples)
Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture' | ForEach-Object {
    $props = Get-ItemProperty -LiteralPath (Join-Path $_.PSPath Properties)
    [pscustomobject]@{
        Output=$props.'{a45c254e-df1c-4efd-8020-67d146a850e0},2'
        Device=$props.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
        State=$_.GetValue('DeviceState')
        Endpoint=$_.PSChildName
    }
} | Where-Object Device -match 'Realtek|Omni' | Format-Table
Get-Process -Name 'SteelSeries*','lghub*','razer*','iCUE*' -ErrorAction SilentlyContinue | Group-Object Name | Format-Table Name,Count
Get-ItemProperty 'HKCU:\Control Panel\Mouse' | Format-Table MouseSensitivity,MouseSpeed
$mice = Get-CimInstance Win32_PnPEntity -Filter "PNPClass='Mouse'"
$audioUsb = @($devices | Where-Object { $_.Name -match 'Omni|Arctis' -and $_.Service -like 'usbaudio*' })
foreach ($device in ($audioUsb + @($mice))) {
    $node = $device.DeviceID
    $chain = for ($i=0; $i -lt 12 -and $node; $i++) {
        $entry = Get-PnpDevice -InstanceId $node
        $info = Get-PnpDeviceProperty -InstanceId $node -KeyName DEVPKEY_Device_LocationPaths,DEVPKEY_Device_BusReportedDeviceDesc
        $path = @($info[0].Data)[0]
        "$($entry.FriendlyName) $($entry.Status) $($info[1].Data) $path"
        if ($node -like 'PCI\*' -or $node -like 'ROOT\*') { break }
        $node = (Get-PnpDeviceProperty -InstanceId $node -KeyName DEVPKEY_Device_Parent).Data
    }
    $chain | Format-Table
    if ($device.PNPClass -eq 'Mouse') { continue }
    $prefix = $device.DeviceID.Split('\')[1].Split('&')[0..1] -join '&'
    Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Kernel-PnP/Configuration';StartTime=(Get-Date).AddDays(-7)} -ErrorAction SilentlyContinue |
        Where-Object { $_.Properties[0].Value -like "*$prefix*" } |
        Select-Object -First 10 TimeCreated,Id,LevelDisplayName | Format-Table
}
$devices | Where-Object Name -match 'Arctis|Omni' |
    Select-Object Name,Service,@{Name='Bus';Expression={$_.DeviceID.Split('\')[0]}} | Format-Table
Get-WinEvent -FilterHashtable @{LogName='System';Id=219,7001;Level=2,3;StartTime=(Get-Date).AddHours(-24)} -ErrorAction SilentlyContinue |
    Where-Object ProviderName -in 'Service Control Manager','Microsoft-Windows-Kernel-PnP' |
    Select-Object TimeCreated,Id,@{Name='Driver or service';Expression={$_.Properties[0].Value}},
        @{Name='Dependency';Expression={($_.Properties[1].Value -split '\\' | Select-Object -First 2) -join '\'}} | Format-List
Get-NetAdapter | Where-Object Status -eq Up | Format-Table Name,InterfaceDescription,LinkSpeed
Get-NetAdapterStatistics | Format-Table Name,ReceivedPacketErrors,OutboundPacketErrors,ReceivedDiscardedPackets,OutboundDiscardedPackets
$logs = @('System') + @(Get-WinEvent -ListLog '*Audio*' -ErrorAction SilentlyContinue |
    Where-Object { $_.IsEnabled -and $_.RecordCount } | Select-Object -ExpandProperty LogName)
foreach ($log in $logs) {
    $filter = @{LogName=$log; StartTime=(Get-Date).AddHours(-24); Level=1,2,3}
    try {
        Get-WinEvent -FilterHashtable $filter | Group-Object ProviderName,Id |
            Select-Object Count,Name,@{Name='Latest';Expression={$_.Group[0].TimeCreated}} | Format-Table
    } catch {
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') { throw }
    }
}
$paths = '\Processor(_Total)\% Processor Time','\Processor(*)\% DPC Time',
    '\Processor(*)\% Interrupt Time','\TCPv4\Segments Retransmitted/sec','\TCPv4\Segments Sent/sec'
$frames = Get-Counter -Counter $paths -MaxSamples $Samples
$frames.CounterSamples | Group-Object { $_.Path.Split('\')[-1] } | ForEach-Object {
    $stats = $_.Group | Measure-Object CookedValue -Average -Maximum
    [pscustomobject]@{Metric=$_.Name; Mean=[math]::Round($stats.Average,2); Peak=[math]::Round($stats.Maximum,2)}
} | Format-Table
if ($CheckNetwork) {
    $gateway = Get-NetRoute -DestinationPrefix '0.0.0.0/0' | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } |
        Select-Object -First 1 -ExpandProperty NextHop
    $ping = [Net.NetworkInformation.Ping]::new()
    try {
        foreach ($target in @($gateway,'1.1.1.1')) {
            $times = @(foreach ($i in 1..$Samples) {
                $reply = $ping.Send($target,1000)
                if ($reply.Status -eq 'Success') { $reply.RoundtripTime }
            })
            $stats = $times | Measure-Object -Average -Maximum
            [pscustomobject]@{Target=($target -eq $gateway ? 'Gateway' : 'Cloudflare')
                Sent=$Samples; Replies=$times.Count; MeanMs=$stats.Average; PeakMs=$stats.Maximum}
        }
    } finally { $ping.Dispose() }
}
if ($services.Status -contains 'Stopped') { throw 'An audio service is stopped.' }
if (-not ($devices | Where-Object { $_.PNPClass -eq 'AudioEndpoint' -and $_.Status -eq 'OK' })) {
    throw 'No healthy audio endpoint detected.'
}
