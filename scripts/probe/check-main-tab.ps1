Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
. "F:\同花顺\common.ps1"
. "F:\同花顺\lib.ps1"
$AE=[System.Windows.Automation.AutomationElement]; $TS=[System.Windows.Automation.TreeScope]
$a=Get-AppWindow; $win=$a.El
Remember-WindowState $a.Handle | Out-Null
if ([ThsWinComm.Native]::IsIconic($a.Handle)) { [ThsWinComm.Native]::ShowWindow($a.Handle,9)|Out-Null; Start-Sleep -Milliseconds 1200 }
$rb=New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty,[System.Windows.Automation.ControlType]::RadioButton)
foreach($t in $win.FindAll($TS::Descendants,$rb)){
  try{
    $r=$t.Current.BoundingRectangle
    if([int]$r.Y -ge 0 -and [int]$r.Y -lt 40 -and $t.Current.Name){
      $sel=$false; $sp=$null
      if($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern,[ref]$sp)){ $sel=$sp.Current.IsSelected }
      "  RadioButton [{0}] Y={1} sel={2}" -f $t.Current.Name, [int]$r.Y, $sel
    }
  }catch{}
}
Restore-WindowState | Out-Null
