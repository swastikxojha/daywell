$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$buildScript = Join-Path $PSScriptRoot 'build-personal-windows.ps1'
& $buildScript
if ($LASTEXITCODE -ne 0) { throw 'The Windows build did not complete.' }

$sourceDirectory = Join-Path $projectRoot 'client\build\windows\x64\runner\Release'
$installDirectory = Join-Path $env:LOCALAPPDATA 'Programs\Daywell'
$appPath = Join-Path $installDirectory 'daywell.exe'
if (-not (Test-Path -LiteralPath (Join-Path $sourceDirectory 'daywell.exe'))) { throw 'The Windows app executable was not created.' }
New-Item -ItemType Directory -Path $installDirectory -Force | Out-Null
Copy-Item -Path (Join-Path $sourceDirectory '*') -Destination $installDirectory -Recurse -Force

$shortcutDirectory = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
New-Item -ItemType Directory -Path $shortcutDirectory -Force | Out-Null
$shortcutPath = Join-Path $shortcutDirectory 'Daywell.lnk'
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = $appPath
$shortcut.WorkingDirectory = $installDirectory
$shortcut.IconLocation = "$appPath,0"
$shortcut.Description = 'Daywell personal planner'
$shortcut.Save()

$nativeSource = @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

[StructLayout(LayoutKind.Sequential, Pack = 4)]
public struct DaywellPropertyKey { public Guid formatId; public uint propertyId; }
[StructLayout(LayoutKind.Explicit)]
public struct DaywellPropVariant { [FieldOffset(0)] public ushort type; [FieldOffset(8)] public IntPtr value; }
[ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface DaywellPropertyStore {
    [PreserveSig] int GetCount(out uint count);
    [PreserveSig] int GetAt(uint index, out DaywellPropertyKey key);
    [PreserveSig] int GetValue(ref DaywellPropertyKey key, out DaywellPropVariant value);
    [PreserveSig] int SetValue(ref DaywellPropertyKey key, ref DaywellPropVariant value);
    [PreserveSig] int Commit();
}
public static class DaywellShortcutIdentity {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int SHGetPropertyStoreFromParsingName(string path, IntPtr bindContext, uint flags, ref Guid iid, out DaywellPropertyStore store);
    public static void SetAppId(string shortcutPath, string appId) {
        Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
        DaywellPropertyStore store;
        Marshal.ThrowExceptionForHR(SHGetPropertyStoreFromParsingName(shortcutPath, IntPtr.Zero, 2, ref iid, out store));
        DaywellPropertyKey key = new DaywellPropertyKey { formatId = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), propertyId = 5 };
        DaywellPropVariant value = new DaywellPropVariant { type = 31, value = Marshal.StringToCoTaskMemUni(appId) };
        try { Marshal.ThrowExceptionForHR(store.SetValue(ref key, ref value)); Marshal.ThrowExceptionForHR(store.Commit()); }
        finally { Marshal.FreeCoTaskMem(value.value); Marshal.ReleaseComObject(store); }
    }
}
'@
if (-not ('DaywellShortcutIdentity' -as [type])) { Add-Type -TypeDefinition $nativeSource }
[DaywellShortcutIdentity]::SetAppId($shortcutPath, 'com.swastik.daywell')

$currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$startAction = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'start-personal-after-login.ps1')`""
$startTrigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
$startSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName 'Daywell Personal Sync' -Action $startAction -Trigger $startTrigger -Settings $startSettings -User $currentUser -RunLevel Limited -Description 'Starts the private Daywell service and app after you sign in.' -Force | Out-Null

Write-Host "Installed Daywell in $installDirectory"
Write-Host "Start menu shortcut: $shortcutPath"
Write-Host 'The private sync service is set to start after you sign in to Windows.'
Start-Process -FilePath $appPath -WorkingDirectory $installDirectory
