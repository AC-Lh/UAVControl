# 把 Gazebo 窗口切换到前台（WSLg 的窗口有时会被其他窗口遮挡）
Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public class FocusGz {
    public delegate bool CB(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(CB cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool f);

    public static IntPtr Target = IntPtr.Zero;

    public static void Find() {
        Target = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            if (!IsWindowVisible(h)) return true;
            StringBuilder sb = new StringBuilder(256);
            GetWindowText(h, sb, 256);
            string t = sb.ToString();
            if (t.Contains("Gazebo Sim")) Target = h;
            return true;
        }, IntPtr.Zero);
    }
}
"@

[FocusGz]::Find()
$h = [FocusGz]::Target
if ($h -eq [IntPtr]::Zero) {
    Write-Host "  未找到 Gazebo 窗口（可能仍在加载，稍后 Alt+Tab 查看）"
    exit 0
}

[FocusGz]::ShowWindow($h, 9) | Out-Null

# 短暂置顶触发重绘，再恢复为普通窗口
[FocusGz]::SetWindowPos($h, [IntPtr](-1), 0, 0, 0, 0, 0x0043) | Out-Null
Start-Sleep -Milliseconds 1500
[FocusGz]::SetWindowPos($h, [IntPtr](-2), 0, 0, 0, 0, 0x0043) | Out-Null

# 借前台线程输入队列强切前台
$procId = [uint32]0
$tidTarget = [FocusGz]::GetWindowThreadProcessId($h, [ref]$procId)
$procId2 = [uint32]0
$tidFore = [FocusGz]::GetWindowThreadProcessId([FocusGz]::GetForegroundWindow(), [ref]$procId2)
$tidSelf = [FocusGz]::GetCurrentThreadId()
[FocusGz]::AttachThreadInput($tidSelf, $tidTarget, $true) | Out-Null
[FocusGz]::AttachThreadInput($tidSelf, $tidFore, $true) | Out-Null
[FocusGz]::BringWindowToTop($h) | Out-Null
[FocusGz]::SetForegroundWindow($h) | Out-Null
[FocusGz]::AttachThreadInput($tidSelf, $tidTarget, $false) | Out-Null
[FocusGz]::AttachThreadInput($tidSelf, $tidFore, $false) | Out-Null

Write-Host "  已尝试将 Gazebo 窗口切到前台"
