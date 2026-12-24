<#
.SYNOPSIS
Summarize mouse motion report timing while moving continuously. No coordinates are logged.
.PARAMETER Seconds
Duration of the foreground test.
.EXAMPLE
pwsh -NoProfile -File ./tools/Test-MouseReportTiming.ps1 -Seconds 12
#>
[CmdletBinding()]
param([ValidateRange(3,60)][int]$Seconds = 12)
$ErrorActionPreference = 'Stop'
Get-ItemProperty 'HKCU:\Control Panel\Mouse' | Format-List MouseSensitivity,MouseSpeed
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text;
using System.Text.RegularExpressions;
public static class MotionTiming {
    public static string ActiveMouse;
    [StructLayout(LayoutKind.Sequential)]
    struct Device { public ushort page,usage; public uint flags; public IntPtr target; }
    [StructLayout(LayoutKind.Sequential)]
    struct Msg { public IntPtr window; public uint id; public IntPtr w,l; public uint time; public int x,y,extra; }
    [DllImport("user32.dll", CharSet=CharSet.Unicode,SetLastError=true)]
    static extern IntPtr CreateWindowEx(int ex,string cls,string title,int style,int x,int y,int w,int h,IntPtr parent,IntPtr menu,IntPtr instance,IntPtr param);
    [DllImport("user32.dll")] static extern bool DestroyWindow(IntPtr window);
    [DllImport("user32.dll",SetLastError=true)] static extern bool RegisterRawInputDevices(ref Device device,uint n,int size);
    [DllImport("user32.dll")] static extern bool PeekMessageW(out Msg msg,IntPtr window,uint min,uint max,uint remove);
    [DllImport("user32.dll")] static extern IntPtr DispatchMessageW(ref Msg msg);
    [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr handle,uint cmd,IntPtr data,ref uint size,uint header);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern uint GetRawInputDeviceInfo(IntPtr handle,uint cmd,StringBuilder data,ref uint size);
    [DllImport("user32.dll")] static extern uint MsgWaitForMultipleObjectsEx(uint count,IntPtr handles,uint ms,uint mask,uint flags);
    [DllImport("user32.dll")] static extern bool SystemParametersInfoW(uint action,uint param,out int value,uint flags);
    public static void Run(int seconds) {
        if(SystemParametersInfoW(112,0,out int speed,0)) Console.WriteLine($"Live Windows pointer speed {speed}/20");
        var window=CreateWindowEx(0,"STATIC","",0,0,0,0,0,new IntPtr(-3),IntPtr.Zero,IntPtr.Zero,IntPtr.Zero);
        if(window==IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        var device=new Device{page=1,usage=2,flags=256,target=window};
        var buffer=Marshal.AllocHGlobal(128);
        var times=new Dictionary<IntPtr,List<uint>>();
        try {
            if(!RegisterRawInputDevices(ref device,1,Marshal.SizeOf<Device>())) throw new System.ComponentModel.Win32Exception();
            var timer=Stopwatch.StartNew();
            while(timer.Elapsed.TotalSeconds<seconds) {
                if(!PeekMessageW(out Msg msg,window,0,0,1)) {
                    MsgWaitForMultipleObjectsEx(0,IntPtr.Zero,20,1024,4);
                    continue;
                }
                if(msg.id==255) {
                    uint size=128, header=(uint)(8+2*IntPtr.Size);
                    uint n=GetRawInputData(msg.l,0x10000003,buffer,ref size,header);
                    if(n<=128 && n>=header+24 && Marshal.ReadInt32(buffer)==0 &&
                        (Marshal.ReadInt32(buffer,(int)header+12)!=0 || Marshal.ReadInt32(buffer,(int)header+16)!=0)) {
                        var handle=Marshal.ReadIntPtr(buffer,8);
                        if(!times.ContainsKey(handle)) times[handle]=new List<uint>();
                        times[handle].Add((uint)timer.ElapsedMilliseconds);
                    }
                }
                DispatchMessageW(ref msg);
            }
            if(times.Count==0) Console.WriteLine("No motion observed");
            foreach(var pair in times) {
                var name=new StringBuilder(512); uint len=512;
                GetRawInputDeviceInfo(pair.Key,0x20000007,name,ref len);
                var model=Regex.Match(name.ToString(),@"VID_\w{4}&PID_\w{4}",RegexOptions.IgnoreCase).Value;
                var parts=name.ToString().Split('#');
                if(parts.Length>=3) ActiveMouse="HID\\"+parts[1]+"\\"+parts[2];
                var t=pair.Value;
                var gaps=new List<uint>(); int pauses=0;
                for(int i=1;i<t.Count;i++) {
                    uint gap=t[i]-t[i-1];
                    if(gap>100) pauses++; else gaps.Add(gap);
                }
                Console.WriteLine($"{model} motion reports={t.Count} span={t[t.Count-1]-t[0]}ms pauses over 100ms={pauses}");
                if(gaps.Count>0) {
                    gaps.Sort();
                    Console.WriteLine($"Intervals <=100ms: median={gaps[gaps.Count/2]}ms p95={gaps[(int)(gaps.Count*.95)]}ms over 20ms={gaps.FindAll(x=>x>20).Count}/{gaps.Count}");
                }
            }
        } finally {
            device.flags=1; device.target=IntPtr.Zero;
            RegisterRawInputDevices(ref device,1,Marshal.SizeOf<Device>());
            DestroyWindow(window); Marshal.FreeHGlobal(buffer);
        }
    }
}
'@
[MotionTiming]::Run($Seconds)
$parent = [MotionTiming]::ActiveMouse
for ($depth=0; $depth -lt 5 -and $parent; $depth++) {
    if ($parent -like 'USB\*') {
        $path = Get-PnpDeviceProperty -InstanceId $parent -KeyName DEVPKEY_Device_LocationPaths
        "Active receiver path $($path.Data[0])"
        break
    }
    $parent = (Get-PnpDeviceProperty -InstanceId $parent -KeyName DEVPKEY_Device_Parent).Data
}
Get-PnpDevice -PresentOnly -Class USB | Where-Object InstanceId -match '^USB\\VID_046D&PID_' |
    ForEach-Object {
        $location = Get-PnpDeviceProperty -InstanceId $_.InstanceId -KeyName DEVPKEY_Device_LocationPaths
        [pscustomobject]@{Model=$_.InstanceId.Split('\')[1];Path=$location.Data[0]}
    } | Format-Table
