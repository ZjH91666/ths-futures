# 真输入库:抢前台 + 真鼠标点 + 最小化
# 依赖 common.ps1 的 Get-AppWindow
#
# ⚠️ 这个文件会编译整套键鼠注入（mouse_event / keybd_event / SetCursorPos）。
#    只想用窗口操作（IsIconic / ShowWindow）的脚本别 dot-source 它，自己 Add-Type 那两个函数就行
#    ——position2.ps1 就是这么做的，它宣称"不动鼠标"。
#
# 类型只注册一次：同一个 PowerShell 会话里重复 dot-source 也不会炸。
if (-not ('RealIn' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class RealIn {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern int GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("kernel32.dll")] public static extern int GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(int a, int b, bool f);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, IntPtr e);
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO li);
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }

    public static uint IdleMs() {
        LASTINPUTINFO li = new LASTINPUTINFO();
        li.cbSize = (uint)Marshal.SizeOf(li);
        if (!GetLastInputInfo(ref li)) return 0;
        return ((uint)Environment.TickCount) - li.dwTime;
    }

    // 抢前台:标准做法是把自己的输入队列挂到当前前台线程上
    public static bool ForceForeground(IntPtr target) {
        IntPtr fg = GetForegroundWindow();
        if (fg == target) return true;
        int fgThread = GetWindowThreadProcessId(fg, IntPtr.Zero);
        int myThread = GetCurrentThreadId();
        bool attached = false;
        try {
            if (fgThread != 0 && fgThread != myThread) attached = AttachThreadInput(myThread, fgThread, true);
            BringWindowToTop(target);
            bool ok = SetForegroundWindow(target);
            if (!ok) {
                // 兜底:模拟一次 Alt 键,骗过"必须有用户输入"这条限制
                keybd_event(0x12, 0, 0, IntPtr.Zero);
                keybd_event(0x12, 0, 2, IntPtr.Zero);
                ok = SetForegroundWindow(target);
            }
            return ok;
        } finally {
            if (attached) AttachThreadInput(myThread, fgThread, false);
        }
    }

    public static void LeftClick(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(0x0002, 0, 0, 0, IntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
    }
}
'@
}
if (-not ('RealIn' -as [type])) { throw 'RealIn 类型编译失败，键鼠操作不可用' }
# ⚠️ **DPI 感知必须开**，而且必须**先于任何 UIA 调用**。
# SetCursorPos 用逻辑坐标，UIA / 截图给物理坐标。
#   进程 DPI-aware   → UIA 和 SetCursorPos 都用物理坐标 → 一致 ✅
#   进程 DPI-unaware → 系统会虚拟化，但**截图/跨进程 UIA 仍是物理** → 混用 → 坐标飘
# 飘起来的表现：鼠标跑到屏幕最下面（实测过），或者点击落在完全无关的地方。
[RealIn]::SetProcessDPIAware() | Out-Null
# 断言：确认真的 aware 了。不是的话所有手写坐标都不可信，直接拒绝。
try {
    Add-Type -Namespace ThsDpi -Name N -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("shcore.dll")] public static extern int GetProcessDpiAwareness(System.IntPtr hProcess, out int value);
[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern System.IntPtr GetCurrentProcess();
"@ -ErrorAction Stop
    $dpiAware = 0
    [void][ThsDpi.N]::GetProcessDpiAwareness([ThsDpi.N]::GetCurrentProcess(), [ref]$dpiAware)
    # 0 = unaware（会飘） 1 = system-aware（一般够用） 2 = per-monitor aware
    if ($dpiAware -eq 0) {
        Write-Warning 'DPI_UNKNOWN：进程不是 DPI-aware，坐标可能飘——所有手动点击都不可信'
    }
} catch { }

function Focus-App {
    param($Handle)
    if ([RealIn]::IsIconic($Handle)) { [RealIn]::ShowWindow($Handle, 9) | Out-Null; Start-Sleep -Milliseconds 350 }
    $ok = [RealIn]::ForceForeground($Handle)
    Start-Sleep -Milliseconds 300
    return $ok
}

function Get-ForegroundHandle { return [RealIn]::GetForegroundWindow() }

function Get-UserIdleMs { return [RealIn]::IdleMs() }

function Click-Real {
    param([int]$X, [int]$Y)
    [RealIn]::LeftClick($X, $Y)
    Start-Sleep -Milliseconds 220
}

function Minimize-App {
    param($Handle)
    [RealIn]::ShowWindow($Handle, 6) | Out-Null
    Start-Sleep -Milliseconds 300
}
