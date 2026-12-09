Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "F:\同花顺\common.ps1"
. "F:\同花顺\lib.ps1"
. "F:\同花顺\layout.ps1"
$AE=[System.Windows.Automation.AutomationElement]; $TS=[System.Windows.Automation.TreeScope]
$a=Get-AppWindow; $win=$a.El
Remember-WindowState $a.Handle | Out-Null
if ([ThsWinComm.Native]::IsIconic($a.Handle)) { [ThsWinComm.Native]::ShowWindow($a.Handle,9)|Out-Null; Start-Sleep -Milliseconds 900 }
if (Select-Tab $win '成交') {
  Start-Sleep -Milliseconds 800
  # 表头（DataGrid 的 Header）
  $hc=New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty,[System.Windows.Automation.ControlType]::Header)
  foreach($h in $win.FindAll($TS::Descendants,$hc)){
    try{
      $items=@($h.FindAll($TS::Descendants,(New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty,[System.Windows.Automation.ControlType]::HeaderItem))))
      if ($items.Count -gt 0) {
        "HeaderItems=$($items.Count)"
        $i=0
        foreach($it in $items){ "  c$i = [$($it.Current.Name)]"; $i++ }
      }
    }catch{}
  }
}
Restore-WindowState | Out-Null
