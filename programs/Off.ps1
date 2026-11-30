# Off: keeps the light dark.
param($LightRoot)

$Name = 'Off'
$Order = 99
$FlashColor = '303030'   # dim white blink when this program is picked

function Get-Light { @{ Color = '000000'; Label = 'Light off' } }

Export-ModuleMember -Function Get-Light
