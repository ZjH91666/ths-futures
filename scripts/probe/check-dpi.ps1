. "F:\同花顺\lib.ps1"
$dpiAware = 0
try {
  [void][ThsDpi.N]::GetProcessDpiAwareness([ThsDpi.N]::GetCurrentProcess(), [ref]$dpiAware)
  "进程 DPI awareness = $dpiAware  (0=unaware 1=system 2=permonitor)"
} catch { "读不到: $_" }
# 再看系统 DPI
Add-Type -Namespace D2 -Name N -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern System.IntPtr GetDC(System.IntPtr h);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int ReleaseDC(System.IntPtr h, System.IntPtr hdc);
[System.Runtime.InteropServices.DllImport("gdi32.dll")] public static extern int GetDeviceCaps(System.IntPtr hdc, int i);
"@
$hdc=[D2.N]::GetDC([IntPtr]::Zero)
$dpi=[D2.N]::GetDeviceCaps($hdc,88)
[void][D2.N]::ReleaseDC([IntPtr]::Zero,$hdc)
"系统 DPI = $dpi (96=100%)"
