# win-script: pick apps from apps.json in a window and install them with winget.
# Run from the web:  irm https://raw.githubusercontent.com/eloymelo/win-script/main/install_app.ps1 | iex
# Or locally: right-click install_app.ps1 > Run with PowerShell. It asks for admin rights by itself.

$repoRaw = 'https://raw.githubusercontent.com/eloymelo/win-script/main'
$webDir = Join-Path $env:LOCALAPPDATA 'win-script'

# --- Started with irm | iex: there is no file, so download the script and the list first -------
$scriptFile = $PSCommandPath
$fromIex = -not $scriptFile
if ($fromIex) {
	Write-Host 'Downloading win-script...' -ForegroundColor Cyan
	try {
		[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
		New-Item -ItemType Directory -Force -Path $webDir | Out-Null
		$client = New-Object Net.WebClient
		foreach ($file in 'install_app.ps1', 'apps.json') {
			$client.DownloadFile("$repoRaw/$file", (Join-Path $webDir $file))
		}
	} catch {
		Write-Host "Download failed: $($_.Exception.Message)" -ForegroundColor Red
		return
	}
	$scriptFile = Join-Path $webDir 'install_app.ps1'
}

# --- Restart as admin, in Windows PowerShell (STA), if needed ----------------------------------
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = (New-Object Security.Principal.WindowsPrincipal $identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$isSta = [Threading.Thread]::CurrentThread.GetApartmentState() -eq 'STA'
if ($fromIex -or -not $isAdmin -or -not $isSta -or $PSVersionTable.PSEdition -ne 'Desktop') {
	$arguments = "-NoProfile -STA -ExecutionPolicy Bypass -File `"$scriptFile`""
	try {
		if ($isAdmin) {
			Start-Process powershell.exe -ArgumentList $arguments
		} else {
			Start-Process powershell.exe -ArgumentList $arguments -Verb RunAs
		}
	} catch {
		Write-Host 'win-script needs admin rights to install apps.' -ForegroundColor Red
	}
	# return, not exit: under iex, exit would close the PowerShell window it was typed into.
	return
}

# A copy downloaded by the one-liner is replaced on every run.
$isWebCopy = $PSScriptRoot -eq $webDir
if ($isWebCopy) {
	$selectionDir = [Environment]::GetFolderPath('MyDocuments')
} else {
	$selectionDir = $PSScriptRoot
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$appsFile = Join-Path $PSScriptRoot 'apps.json'

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
	[Windows.MessageBox]::Show("winget was not found.`n`nUpdate 'App Installer' from the Microsoft Store, then run this again.", 'win-script') | Out-Null
	exit 1
}
if (-not (Test-Path $appsFile)) {
	[Windows.MessageBox]::Show("apps.json was not found next to the script:`n$appsFile", 'win-script') | Out-Null
	exit 1
}

# winget prints UTF-8; read it as UTF-8.
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# --- One app in the list ----------------------------------------------------------------------
if (-not ('WinScriptApp' -as [type])) {
	Add-Type -TypeDefinition @'
using System.ComponentModel;
public class WinScriptApp : INotifyPropertyChanged {
	public event PropertyChangedEventHandler PropertyChanged;
	private void Raise(string name) {
		PropertyChangedEventHandler handler = PropertyChanged;
		if (handler != null) handler(this, new PropertyChangedEventArgs(name));
	}
	public string Name { get; set; }
	public string Id { get; set; }
	public string Category { get; set; }
	public string[] Args { get; set; }
	private bool isChecked;
	public bool IsChecked {
		get { return isChecked; }
		set { if (isChecked != value) { isChecked = value; Raise("IsChecked"); } }
	}
	private bool installed;
	public bool Installed {
		get { return installed; }
		set { installed = value; Raise("Installed"); Raise("CanSelect"); }
	}
	public bool CanSelect { get { return !installed; } }
	private string status = "";
	public string Status {
		get { return status; }
		set { status = value ?? ""; Raise("Status"); Raise("Tone"); }
	}
	// Picks the status colour: good (green), busy, bad (accent) or plain.
	public string Tone {
		get {
			if (status == "installed" || status.StartsWith("done") || status == "already installed" || status == "up to date") return "good";
			if (status == "installing...") return "busy";
			if (status.StartsWith("failed")) return "bad";
			return "";
		}
	}
}
'@
}

# --- apps.json ----------------------------------------------------------------------------------
function ConvertTo-JsonText([string]$text) {
	$escaped = $text.Replace('\', '\\').Replace('"', '\"').Replace("`t", '\t').Replace("`r", '\r').Replace("`n", '\n')
	'"' + $escaped + '"'
}

function Read-AppList {
	$items = New-Object 'System.Collections.ObjectModel.ObservableCollection[WinScriptApp]'
	$data = Get-Content $appsFile -Raw -Encoding UTF8 | ConvertFrom-Json
	foreach ($entry in $data) {
		$app = New-Object WinScriptApp
		$app.Name = $entry.name
		$app.Id = $entry.id
		$app.Category = $entry.category
		if ($entry.args) { $app.Args = [string[]]@($entry.args) } else { $app.Args = [string[]]@() }
		$items.Add($app)
	}
	, $items
}

# One app per line, so edits to the list stay easy to read in git.
function Save-AppList {
	$lines = foreach ($app in $apps) {
		$parts = @(
			'"category":' + (ConvertTo-JsonText $app.Category),
			'"name":' + (ConvertTo-JsonText $app.Name),
			'"id":' + (ConvertTo-JsonText $app.Id)
		)
		if ($app.Args.Count -gt 0) {
			$parts += '"args":[' + (($app.Args | ForEach-Object { ConvertTo-JsonText $_ }) -join ',') + ']'
		}
		'  {' + ($parts -join ',') + '}'
	}
	$text = "[`n" + ($lines -join ",`n") + "`n]`n"
	[IO.File]::WriteAllText($appsFile, $text, (New-Object Text.UTF8Encoding $false))
}

$apps = Read-AppList

# --- Background worker: winget runs here so the window never freezes -------------------------
$sync = [hashtable]::Synchronized(@{ Queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]' })

$worker = {
	param($sync, $mode, $jobs)
	function Send($message) { $sync.Queue.Enqueue($message) }
	$common = @('--accept-source-agreements', '--disable-interactivity')

	try {
		if ($mode -eq 'scan') {
			$file = Join-Path $env:TEMP 'win-script-installed.json'
			Remove-Item $file -ErrorAction SilentlyContinue
			& winget export -o $file --accept-source-agreements *> $null
			$ids = @()
			if (Test-Path $file) {
				$export = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json
				foreach ($source in $export.Sources) {
					foreach ($package in $source.Packages) { $ids += $package.PackageIdentifier }
				}
				Remove-Item $file -ErrorAction SilentlyContinue
			}
			Send @{ Type = 'scan'; Ids = $ids }
		}
		elseif ($mode -eq 'install') {
			foreach ($job in $jobs) {
				Send @{ Type = 'start'; Id = $job.Id; Name = $job.Name }
				$argv = @('install', '--id', $job.Id, '--exact', '--silent', '--accept-package-agreements') + $common + $job.Args
				& winget @argv 2>&1 | ForEach-Object { Send @{ Type = 'line'; Text = "$_" } }
				Send @{ Type = 'end'; Id = $job.Id; Code = $LASTEXITCODE }
			}
		}
		elseif ($mode -eq 'upgrade') {
			Send @{ Type = 'start'; Id = ''; Name = 'all installed apps' }
			$argv = @('upgrade', '--all', '--silent', '--accept-package-agreements') + $common
			& winget @argv 2>&1 | ForEach-Object { Send @{ Type = 'line'; Text = "$_" } }
			Send @{ Type = 'end'; Id = ''; Code = $LASTEXITCODE }
		}
	} catch {
		Send @{ Type = 'line'; Text = "Error: $($_.Exception.Message)" }
	} finally {
		# Always sent, so the window never stays locked.
		Send @{ Type = 'finished'; Mode = $mode }
	}
}

$script:busy = $false
$script:runner = $null
$script:handle = $null
$script:mode = ''
$script:total = 0
$script:doneCount = 0
$script:failedCount = 0
$script:current = $null
$script:installedIds = $null

function Start-Worker([string]$mode, $jobs) {
	$script:busy = $true
	$script:mode = $mode
	Set-Busy $true
	$ps = [PowerShell]::Create()
	[void]$ps.AddScript($worker).AddArgument($sync).AddArgument($mode).AddArgument($jobs)
	$script:runner = $ps
	$script:handle = $ps.BeginInvoke()
}

# --- Theme: Ritmo's colours, light or dark like Windows' app setting ----------------------------
$isDark = $false
try {
	$isDark = (Get-ItemPropertyValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme) -eq 0
} catch { }

# name = light, dark (the same values as Ritmo's Theme in Helpers.swift)
$palette = @{
	Bg = '#FAF7F2', '#191714'
	Panel = '#F1EBE1', '#24211C'
	Ink = '#2A2420', '#EEE7DC'
	Mute = '#786B60', '#A89E91'
	Line = '#E0D6C7', '#3A342C'
	Accent = '#A2432B', '#E48D6F'
	OnAccent = '#FFFFFF', '#191714'
	Green = '#53703F', '#A3C784'
}
$colors = @{}
foreach ($key in $palette.Keys) { $colors[$key] = $palette[$key][[int]$isDark] }

# Brushes and control styles shared by both windows. Windows' own button, checkbox and
# scrollbar looks ignore colours, so these replace them.
$themeXaml = @'
<SolidColorBrush x:Key="Bg" Color="%Bg%"/>
<SolidColorBrush x:Key="Panel" Color="%Panel%"/>
<SolidColorBrush x:Key="Ink" Color="%Ink%"/>
<SolidColorBrush x:Key="Mute" Color="%Mute%"/>
<SolidColorBrush x:Key="Line" Color="%Line%"/>
<SolidColorBrush x:Key="Accent" Color="%Accent%"/>
<SolidColorBrush x:Key="OnAccent" Color="%OnAccent%"/>
<SolidColorBrush x:Key="Green" Color="%Green%"/>
<SolidColorBrush x:Key="{x:Static SystemColors.ControlBrushKey}" Color="%Panel%"/>

<Style TargetType="Button">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Background" Value="{StaticResource Panel}"/>
  <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
  <Setter Property="Padding" Value="12,5"/>
  <Setter Property="Margin" Value="6,0,0,0"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Button">
        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                BorderThickness="1" CornerRadius="5" Padding="{TemplateBinding Padding}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bd" Property="BorderBrush" Value="{StaticResource Accent}"/>
          </Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="Bd" Property="Opacity" Value="0.8"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False">
            <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
  <Setter Property="Background" Value="{StaticResource Accent}"/>
  <Setter Property="BorderBrush" Value="{StaticResource Accent}"/>
  <Setter Property="Foreground" Value="{StaticResource OnAccent}"/>
  <Style.Triggers>
    <Trigger Property="IsMouseOver" Value="True">
      <Setter Property="Opacity" Value="0.9"/>
    </Trigger>
  </Style.Triggers>
</Style>

<Style TargetType="CheckBox">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="CheckBox">
        <Grid Background="Transparent">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Border x:Name="Box" Width="16" Height="16" CornerRadius="4" BorderThickness="1.5"
                  BorderBrush="{StaticResource Mute}" Background="{StaticResource Bg}" VerticalAlignment="Center">
            <Path x:Name="Mark" Data="M2.5,6.5 L5.5,9.5 L10.5,3.5" Stroke="{StaticResource OnAccent}"
                  StrokeThickness="2" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Grid.Column="1" Margin="7,0,0,0" VerticalAlignment="Center"/>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Box" Property="BorderBrush" Value="{StaticResource Accent}"/>
          </Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{StaticResource Accent}"/>
            <Setter TargetName="Box" Property="BorderBrush" Value="{StaticResource Accent}"/>
            <Setter TargetName="Mark" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False">
            <Setter Property="Opacity" Value="0.45"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="TextBox">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Background" Value="{StaticResource Panel}"/>
  <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
  <Setter Property="BorderThickness" Value="1"/>
  <Setter Property="CaretBrush" Value="{StaticResource Ink}"/>
  <Setter Property="SelectionBrush" Value="{StaticResource Accent}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="TextBox">
        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="5">
          <ScrollViewer x:Name="PART_ContentHost" Focusable="False" Margin="{TemplateBinding Padding}"
                        VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True">
            <Setter TargetName="Bd" Property="BorderBrush" Value="{StaticResource Accent}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style x:Key="ScrollThumb" TargetType="Thumb">
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="Thumb">
        <Border Background="{StaticResource Mute}" Opacity="0.5" CornerRadius="3"/>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="ScrollBar">
  <Setter Property="Width" Value="10"/>
  <Setter Property="MinWidth" Value="10"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ScrollBar">
        <Grid Background="Transparent">
          <Track x:Name="PART_Track" Orientation="Vertical" IsDirectionReversed="True">
            <Track.Thumb>
              <Thumb Style="{StaticResource ScrollThumb}" Margin="2"/>
            </Track.Thumb>
          </Track>
        </Grid>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
  <Style.Triggers>
    <Trigger Property="Orientation" Value="Horizontal">
      <Setter Property="Width" Value="Auto"/>
      <Setter Property="MinWidth" Value="0"/>
      <Setter Property="Height" Value="10"/>
      <Setter Property="MinHeight" Value="10"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Orientation="Horizontal">
                <Track.Thumb>
                  <Thumb Style="{StaticResource ScrollThumb}" Margin="2"/>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Trigger>
  </Style.Triggers>
</Style>

<Style TargetType="ProgressBar">
  <Setter Property="Foreground" Value="{StaticResource Accent}"/>
  <Setter Property="Background" Value="{StaticResource Line}"/>
  <Setter Property="BorderThickness" Value="0"/>
</Style>

<Style TargetType="ToolTip">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Background" Value="{StaticResource Panel}"/>
  <Setter Property="BorderBrush" Value="{StaticResource Line}"/>
</Style>

<Style TargetType="ComboBoxItem">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="Bd" Padding="8,4" Background="Transparent">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True">
            <Setter TargetName="Bd" Property="Background" Value="{StaticResource Line}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="ComboBox">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ComboBox">
        <Grid>
          <Border x:Name="Bd" Background="{StaticResource Panel}" BorderBrush="{StaticResource Line}"
                  BorderThickness="1" CornerRadius="5"/>
          <ToggleButton Focusable="False" HorizontalAlignment="Right" Width="28" Cursor="Hand"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
            <ToggleButton.Template>
              <ControlTemplate TargetType="ToggleButton">
                <Border Background="Transparent">
                  <Path Data="M0,0 L4,4 L8,0" Stroke="{StaticResource Mute}" StrokeThickness="1.5"
                        HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
              </ControlTemplate>
            </ToggleButton.Template>
          </ToggleButton>
          <TextBox x:Name="PART_EditableTextBox" Margin="0,0,28,0" Background="Transparent" BorderThickness="0"
                   Padding="{TemplateBinding Padding}" VerticalContentAlignment="Center"/>
          <Popup x:Name="PART_Popup" Placement="Bottom" AllowsTransparency="True" Focusable="False"
                 IsOpen="{Binding IsDropDownOpen, RelativeSource={RelativeSource TemplatedParent}}">
            <Border Background="{StaticResource Panel}" BorderBrush="{StaticResource Line}" BorderThickness="1"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}" MaxHeight="240">
              <ScrollViewer>
                <ItemsPresenter/>
              </ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocusWithin" Value="True">
            <Setter TargetName="Bd" Property="BorderBrush" Value="{StaticResource Accent}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
<Style TargetType="ListBox">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ListBox">
        <Border Background="{StaticResource Panel}" BorderBrush="{StaticResource Line}" BorderThickness="1" CornerRadius="5">
          <ScrollViewer Focusable="False" Padding="3">
            <ItemsPresenter/>
          </ScrollViewer>
        </Border>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>

<Style TargetType="ListBoxItem">
  <Setter Property="Foreground" Value="{StaticResource Ink}"/>
  <Setter Property="Cursor" Value="Hand"/>
  <Setter Property="Template">
    <Setter.Value>
      <ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="Bd" Padding="8,1" CornerRadius="4" BorderThickness="1" BorderBrush="Transparent" Background="Transparent">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True">
            <Setter TargetName="Bd" Property="Background" Value="{StaticResource Line}"/>
          </Trigger>
          <Trigger Property="IsSelected" Value="True">
            <Setter TargetName="Bd" Property="Background" Value="{StaticResource Line}"/>
            <Setter TargetName="Bd" Property="BorderBrush" Value="{StaticResource Accent}"/>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate>
    </Setter.Value>
  </Setter>
</Style>
'@

function ConvertTo-ThemedXaml([string]$text) {
	$text = $text.Replace('<!--THEME-->', $themeXaml)
	foreach ($key in $colors.Keys) { $text = $text.Replace("%$key%", $colors[$key]) }
	[xml]$text
}

# Dark title bar (Windows 10 and 11) and a title bar in the window's own colour (Windows 11).
if (-not ('WinScriptDwm' -as [type])) {
	Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WinScriptDwm {
	[DllImport("dwmapi.dll")]
	public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
}
'@
}

function ConvertTo-ColorRef([string]$hex) {
	$color = [Windows.Media.ColorConverter]::ConvertFromString($hex)
	[int]$color.R -bor ([int]$color.G -shl 8) -bor ([int]$color.B -shl 16)
}

function Set-TitleBar($win) {
	$handle = (New-Object Windows.Interop.WindowInteropHelper $win).Handle
	$dark = [int]$isDark
	$caption = ConvertTo-ColorRef $colors.Bg
	$text = ConvertTo-ColorRef $colors.Ink
	[void][WinScriptDwm]::DwmSetWindowAttribute($handle, 20, [ref]$dark, 4)
	[void][WinScriptDwm]::DwmSetWindowAttribute($handle, 35, [ref]$caption, 4)
	[void][WinScriptDwm]::DwmSetWindowAttribute($handle, 36, [ref]$text, 4)
}

# --- Window ----------------------------------------------------------------------------------------
$xamlText = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="win-script" Width="1100" Height="780" MinWidth="760" MinHeight="520"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13"
        Background="{DynamicResource Bg}" Foreground="{DynamicResource Ink}">
  <Window.Resources>
    <!--THEME-->
  </Window.Resources>
  <Grid Margin="16">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="150"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <DockPanel Grid.Row="0" Margin="0,0,0,12">
      <StackPanel Orientation="Horizontal" DockPanel.Dock="Right">
        <Button Name="BtnAll" Content="Select all"/>
        <Button Name="BtnNone" Content="Select none"/>
        <Button Name="BtnLoad" Content="Load selection..."/>
        <Button Name="BtnSave" Content="Save selection..."/>
        <Button Name="BtnAdd" Content="Add app..."/>
        <Button Name="BtnRefresh" Content="Refresh"/>
      </StackPanel>
      <TextBlock Text="Search" VerticalAlignment="Center" Margin="0,0,8,0"/>
      <TextBox Name="Search" Padding="4" VerticalContentAlignment="Center" Margin="0,0,6,0"/>
    </DockPanel>

    <Border Grid.Row="1" BorderBrush="{StaticResource Line}" BorderThickness="1" Background="{StaticResource Panel}" CornerRadius="6">
      <ScrollViewer HorizontalScrollBarVisibility="Disabled" VerticalScrollBarVisibility="Auto" Padding="14,0,14,14">
        <ItemsControl Name="AppList">
          <ItemsControl.GroupStyle>
            <GroupStyle>
              <GroupStyle.HeaderTemplate>
                <DataTemplate>
                  <StackPanel Orientation="Horizontal" Margin="0,14,0,6">
                    <TextBlock Text="{Binding Name}" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
                    <Button Content="all / none" Tag="{Binding Name}" Padding="8,1" Margin="10,0,0,0" FontSize="11"/>
                  </StackPanel>
                </DataTemplate>
              </GroupStyle.HeaderTemplate>
            </GroupStyle>
          </ItemsControl.GroupStyle>
          <ItemsControl.ItemsPanel>
            <ItemsPanelTemplate>
              <WrapPanel/>
            </ItemsPanelTemplate>
          </ItemsControl.ItemsPanel>
          <ItemsControl.ItemTemplate>
            <DataTemplate>
              <StackPanel Width="250" Margin="0,3,0,3" ToolTip="{Binding Id}">
                <CheckBox IsChecked="{Binding IsChecked, Mode=TwoWay}" IsEnabled="{Binding CanSelect}">
                  <TextBlock Text="{Binding Name}" TextTrimming="CharacterEllipsis"/>
                </CheckBox>
                <TextBlock Text="{Binding Status}" Margin="23,0,0,0" FontSize="11">
                  <TextBlock.Style>
                    <Style TargetType="TextBlock">
                      <Setter Property="Foreground" Value="{StaticResource Mute}"/>
                      <Style.Triggers>
                        <DataTrigger Binding="{Binding Tone}" Value="good">
                          <Setter Property="Foreground" Value="{StaticResource Green}"/>
                        </DataTrigger>
                        <DataTrigger Binding="{Binding Tone}" Value="busy">
                          <Setter Property="Foreground" Value="{StaticResource Ink}"/>
                        </DataTrigger>
                        <DataTrigger Binding="{Binding Tone}" Value="bad">
                          <Setter Property="Foreground" Value="{StaticResource Accent}"/>
                        </DataTrigger>
                      </Style.Triggers>
                    </Style>
                  </TextBlock.Style>
                </TextBlock>
              </StackPanel>
            </DataTemplate>
          </ItemsControl.ItemTemplate>
        </ItemsControl>
      </ScrollViewer>
    </Border>

    <DockPanel Grid.Row="2" Margin="0,12,0,6">
      <TextBlock Name="StatusText" DockPanel.Dock="Left" Width="360" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      <ProgressBar Name="Progress" Height="6" VerticalAlignment="Center"/>
    </DockPanel>

    <TextBox Grid.Row="3" Name="Log" IsReadOnly="True" FontFamily="Consolas" FontSize="12"
             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" TextWrapping="NoWrap"/>

    <DockPanel Grid.Row="4" Margin="0,12,0,0">
      <Button Name="BtnInstall" DockPanel.Dock="Right" Content="Install selected (0)" FontWeight="SemiBold" Padding="18,6" Style="{StaticResource Primary}"/>
      <Button Name="BtnUpgrade" DockPanel.Dock="Right" Content="Upgrade all" Padding="18,6"/>
      <TextBlock Name="Summary" VerticalAlignment="Center" Foreground="{StaticResource Mute}"/>
    </DockPanel>
  </Grid>
</Window>
'@

$xaml = ConvertTo-ThemedXaml $xamlText
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$window.Add_SourceInitialized({ Set-TitleBar $window })
$ui = @{}
foreach ($name in 'BtnAll', 'BtnNone', 'BtnLoad', 'BtnSave', 'BtnAdd', 'BtnRefresh', 'Search', 'AppList',
	'StatusText', 'Progress', 'Log', 'BtnInstall', 'BtnUpgrade', 'Summary') {
	$ui[$name] = $window.FindName($name)
}
$window.Title = "win-script - $($apps.Count) apps"

$view = [Windows.Data.CollectionViewSource]::GetDefaultView($apps)
$view.GroupDescriptions.Add((New-Object Windows.Data.PropertyGroupDescription 'Category'))
$ui.AppList.ItemsSource = $view

function Test-Visible($app) {
	$query = $ui.Search.Text.Trim()
	if (-not $query) { return $true }
	foreach ($field in $app.Name, $app.Id, $app.Category) {
		if ($field.IndexOf($query, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
	}
	return $false
}
$view.Filter = [Predicate[object]] { param($app) Test-Visible $app }

# --- Helpers ---------------------------------------------------------------------------------------
function Write-Log([string]$text) {
	$ui.Log.AppendText($text + "`r`n")
	$ui.Log.ScrollToEnd()
}

function Update-Summary {
	$selected = @($apps | Where-Object { $_.IsChecked -and $_.CanSelect }).Count
	$installed = @($apps | Where-Object { $_.Installed }).Count
	$ui.BtnInstall.Content = "Install selected ($selected)"
	$ui.Summary.Text = "$($apps.Count) apps, $installed already installed, $selected selected"
}

function Set-Busy([bool]$value) {
	foreach ($name in 'BtnAll', 'BtnNone', 'BtnLoad', 'BtnSave', 'BtnAdd', 'BtnRefresh', 'BtnInstall', 'BtnUpgrade', 'AppList') {
		$ui[$name].IsEnabled = -not $value
	}
	$ui.Progress.IsIndeterminate = $false
	if (-not $value) { $ui.Progress.Value = 0 }
}

# Keeps the log readable: drops winget's spinner, progress bars and colour codes.
function Format-WingetLine([string]$text) {
	$text = $text -replace '\x1B\[[0-9;?]*[A-Za-z]', ''
	$text = $text -replace '[\b]', ''
	$segments = @($text -split "`r" | Where-Object { $_.Trim() })
	if ($segments.Count -eq 0) { return $null }
	$text = $segments[-1].TrimEnd()
	if ($text -match '^[\s\-\\|/]*$') { return $null }
	if ($text.IndexOf([char]0x2588) -ge 0 -or $text.IndexOf([char]0x2592) -ge 0) { return $null }
	if ($text -match '^\s*[\d.,]+\s*[KMG]?B\s*/\s*[\d.,]+\s*[KMG]?B\s*$') { return $null }
	if ($text -match '^\s*\d+\s*%\s*$') { return $null }
	return $text
}

function Get-ResultText([int]$code) {
	switch ($code) {
		0 { return 'done' }
		3010 { return 'done (restart needed)' }
		-1978335135 { return 'already installed' }
		-1978335189 { return 'up to date' }
		default { return ('failed (0x{0:X8})' -f $code) }
	}
}

function Start-Scan {
	$ui.StatusText.Text = 'Checking which apps are already installed...'
	$ui.Progress.IsIndeterminate = $true
	Start-Worker 'scan' $null
	$ui.Progress.IsIndeterminate = $true
}

# --- Messages from the worker ------------------------------------------------------------------
function Receive-Message($message) {
	switch ($message.Type) {
		'line' {
			$text = Format-WingetLine $message.Text
			if ($text) { Write-Log "    $text" }
		}
		'start' {
			$script:current = $apps | Where-Object { $_.Id -eq $message.Id } | Select-Object -First 1
			if ($script:current) { $script:current.Status = 'installing...' }
			$position = $script:doneCount + 1
			if ($script:mode -eq 'install') {
				$ui.StatusText.Text = "[$position/$($script:total)] Installing $($message.Name)..."
				Write-Log "==> [$position/$($script:total)] $($message.Name) ($($message.Id))"
			} else {
				$ui.StatusText.Text = 'Upgrading all installed apps...'
				Write-Log '==> winget upgrade --all'
			}
		}
		'end' {
			$result = Get-ResultText ([int]$message.Code)
			if ($result -like 'failed*') { $script:failedCount++ }
			if ($script:current) { $script:current.Status = $result }
			Write-Log "    $result"
			$script:doneCount++
			if ($script:total -gt 0) { $ui.Progress.Value = 100 * $script:doneCount / $script:total }
		}
		'scan' {
			$found = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
			foreach ($id in $message.Ids) { [void]$found.Add($id) }
			foreach ($app in $apps) {
				$app.Installed = $found.Contains($app.Id)
				if ($app.Installed) {
					$app.IsChecked = $false
					$app.Status = 'installed'
				} elseif ($app.Status -eq 'installed') {
					$app.Status = ''
				}
			}
			$script:installedIds = $found
		}
		'finished' {
			try { $script:runner.EndInvoke($script:handle) } catch { }
			$script:runner.Dispose()
			$script:runner = $null
			$script:busy = $false
			Set-Busy $false
			if ($message.Mode -eq 'install') {
				$ok = $script:total - $script:failedCount
				Write-Log "Finished: $ok of $($script:total) succeeded, $($script:failedCount) failed."
				Write-Log ''
				Start-Scan
				return
			}
			if ($message.Mode -eq 'upgrade') {
				Write-Log 'Upgrade finished.'
				Write-Log ''
				$ui.StatusText.Text = 'Upgrade finished.'
			}
			if ($message.Mode -eq 'scan') {
				$installed = @($apps | Where-Object { $_.Installed }).Count
				$ui.StatusText.Text = "Ready. $installed of $($apps.Count) apps are already installed."
			}
			Update-Summary
		}
	}
}

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(150)
$timer.Add_Tick({
	$message = $null
	while ($sync.Queue.TryDequeue([ref]$message)) { Receive-Message $message }
})

# --- Add app: search winget and suggest a category -------------------------------------------------
# Keywords that point to each category. They are matched against a package's winget tags (strongest),
# its name, publisher and moniker, and its description (weakest). The best score wins; you can still
# change the category before adding. Edit these lists to tune the suggestions.
$categoryHints = [ordered]@{
	'Browsers' = 'browser', 'web-browser', 'chromium', 'gecko'
	'Communication' = 'chat', 'messaging', 'messenger', 'voip', 'email', 'mail', 'communication', 'video-call', 'meeting', 'discord'
	'Security & Privacy' = 'vpn', 'password', 'password-manager', 'security', 'privacy', 'antivirus', 'encryption', 'firewall', '2fa', 'authenticator'
	'Cloud Storage' = 'cloud', 'cloud-storage', 'sync', 'backup', 'onedrive', 'photos'
	'Gaming' = 'game', 'games', 'gaming', 'game-launcher', 'steam', 'mods', 'modding', 'emulator'
	'Development' = 'developer', 'development', 'programming', 'ide', 'git', 'python', 'java', 'nodejs', 'javascript', 'terminal', 'shell', 'cli', 'sdk', 'compiler', 'docker', 'wsl', 'ai', 'llm'
	'Productivity' = 'office', 'productivity', 'pdf', 'notes', 'note-taking', 'markdown', 'document', 'spreadsheet', 'text-editor', 'todo', 'calendar'
	'Media & Entertainment' = 'media', 'video', 'audio', 'music', 'player', 'media-player', 'streaming', 'recording', 'podcast', 'video-editor'
	'Creative Tools' = 'image', 'image-editor', 'photo', 'graphics', 'drawing', 'painting', '3d', 'design', 'modeling', 'vector', 'animation', 'upscaling'
	'File Management' = 'archive', 'zip', 'rar', '7z', 'compression', 'file-manager', 'downloader', 'download-manager', 'torrent', 'bittorrent', 'converter'
	'System Monitoring' = 'monitoring', 'hardware-monitor', 'temperature', 'sensor', 'sensors', 'benchmark', 'cpu', 'gpu', 'diagnostics'
	'System Tools' = 'system', 'utility', 'tweak', 'tweaks', 'partition', 'disk', 'package-manager', 'uninstaller', 'cleaner', 'registry'
	'Customization' = 'customization', 'customize', 'theme', 'taskbar', 'start-menu', 'wallpaper', 'context-menu', 'appearance'
	'Hardware & Drivers' = 'driver', 'drivers', 'mouse', 'keyboard', 'peripheral', 'peripherals', 'rgb', 'headset', 'webcam', 'tablet'
	'Utilities' = 'clock', 'timer', 'file-transfer', 'file-sharing', 'airdrop', 'screenshot', 'clipboard', 'remote-desktop'
	'System Dependencies' = 'runtime', 'redistributable', 'framework', 'dotnet', 'vcredist', 'visual-c++'
}

# Cleans one line of winget output but keeps it whole (table lines included).
function Get-CleanLine([string]$text) {
	$text = $text -replace '\x1B\[[0-9;?]*[A-Za-z]', ''
	$text = $text -replace '[\b]', ''
	$segments = @($text -split "`r" | Where-Object { $_.Trim() })
	if ($segments.Count -eq 0) { return '' }
	$segments[-1].TrimEnd()
}

function Get-TableCell([string]$line, $starts, [int]$column) {
	$start = $starts[$column]
	if ($start -ge $line.Length) { return '' }
	$end = $line.Length
	if ($column + 1 -lt $starts.Count) { $end = [Math]::Min($starts[$column + 1], $line.Length) }
	$line.Substring($start, $end - $start).Trim()
}

# winget search prints a table: header, a line of dashes, then one package per line.
function Find-WingetPackage([string]$query) {
	$lines = @(& winget search $query --accept-source-agreements 2>&1 | ForEach-Object { Get-CleanLine "$_" })
	$dashes = -1
	for ($i = 1; $i -lt $lines.Count; $i++) {
		if ($lines[$i] -match '^-{10,}$') { $dashes = $i; break }
	}
	if ($dashes -lt 1 -or $dashes -ge $lines.Count - 1) { return @() }
	# Column starts = where each header word starts (Name, Id, Version, [Match], [Source]).
	$starts = @([regex]::Matches($lines[$dashes - 1], '(?<!\S)\S') | ForEach-Object { $_.Index })
	if ($starts.Count -lt 3) { return @() }
	$known = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
	foreach ($app in $apps) { [void]$known.Add($app.Id) }
	$results = foreach ($line in $lines[($dashes + 1)..($lines.Count - 1)]) {
		$name = Get-TableCell $line $starts 0
		$id = Get-TableCell $line $starts 1
		# A cut-off ID (ends in ...) can't be installed, so it's left out.
		if (-not $id -or $id -match '\s' -or $id.IndexOf([char]0x2026) -ge 0) { continue }
		# The source (winget or msstore) is the row's last word, which survives uneven spacing.
		$source = ''
		$lastWord = ($line.Trim() -split '\s+')[-1]
		if ($lastWord -in 'winget', 'msstore') { $source = $lastWord }
		$detail = $id
		if ($source) { $detail += "  -  $source" }
		if ($known.Contains($id)) { $detail += '  -  already in your list' }
		[pscustomobject]@{ Name = $name; Id = $id; Detail = $detail }
	}
	@($results)
}

# Reads winget show: the Found line, plain "Key: value" fields and the indented Tags list.
function Get-WingetDetails([string]$id) {
	$lines = @(& winget show --id $id --exact --accept-source-agreements 2>&1 | ForEach-Object { Get-CleanLine "$_" })
	$details = @{ Name = $null; Id = $null; Tags = @(); Fields = @{} }
	$key = $null
	foreach ($line in $lines) {
		if (-not $line.Trim()) { continue }
		if ($line -match '^\s*Found (.+) \[(.+)\]\s*$') {
			$details.Name = $Matches[1].Trim()
			$details.Id = $Matches[2].Trim()
			continue
		}
		if ($line -match '^(\S[^:]*):\s*(.*)$') {
			$key = $Matches[1]
			$details.Fields[$key] = $Matches[2].Trim()
			continue
		}
		if ($key -and $line -match '^\s+(.+)$') {
			if ($key -eq 'Tags') {
				$details.Tags += $Matches[1].Trim()
			} else {
				$details.Fields[$key] = ($details.Fields[$key] + ' ' + $Matches[1].Trim()).Trim()
			}
		}
	}
	if (-not $details.Id) { return $null }
	$details
}

function Get-SuggestedCategory($details) {
	$texts = @(
		@{ Weight = 3; Text = ($details.Tags -join ' ') },
		@{ Weight = 2; Text = "$($details.Name) $($details.Fields['Publisher']) $($details.Fields['Moniker'])" },
		@{ Weight = 1; Text = "$($details.Fields['Description'])" }
	)
	$best = ''
	$bestScore = 0
	foreach ($category in $categoryHints.Keys) {
		$score = 0
		foreach ($entry in $texts) {
			$text = $entry.Text.ToLowerInvariant()
			foreach ($hint in $categoryHints[$category]) {
				if ($text -match ('(^|[^a-z0-9+])' + [regex]::Escape($hint) + '($|[^a-z0-9+])')) { $score += $entry.Weight }
			}
		}
		if ($score -gt $bestScore) { $best = $category; $bestScore = $score }
	}
	$best
}

# Lets the window repaint (status text, wait cursor) before a slow winget call.
function Invoke-Repaint {
	$script:addDialog.Dispatcher.Invoke([Action] { }, [Windows.Threading.DispatcherPriority]::Background)
}

# Fills the ID, name and suggested category from winget show.
function Set-FromWinget([string]$id, [string]$preferredName) {
	$script:addStatus.Text = "Reading $id from winget..."
	$script:addDialog.Cursor = [Windows.Input.Cursors]::Wait
	Invoke-Repaint
	$details = Get-WingetDetails $id
	$script:addDialog.Cursor = $null
	if (-not $details) {
		$script:addStatus.Text = "winget found no package with the ID '$id'. Check the spelling, or use the search above."
		return
	}
	$script:newId.Text = $details.Id
	if ($preferredName -and $preferredName.IndexOf([char]0x2026) -lt 0) {
		$script:newName.Text = $preferredName
	} else {
		$script:newName.Text = $details.Name
	}
	$category = Get-SuggestedCategory $details
	$tags = ''
	if ($details.Tags.Count -gt 0) { $tags = ' Tags: ' + (($details.Tags | Select-Object -First 8) -join ', ') + '.' }
	if ($category) {
		$script:newCategory.Text = $category
		$script:addStatus.Text = "Suggested category: $category. Change it if it doesn't fit.$tags"
	} else {
		$script:newCategory.Text = ''
		$script:addStatus.Text = "No category matched; pick one or type a new one.$tags"
	}
}

$addXamlText = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add app" Width="560" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterOwner" FontFamily="Segoe UI" FontSize="13"
        Background="{DynamicResource Bg}" Foreground="{DynamicResource Ink}">
  <Window.Resources>
    <!--THEME-->
  </Window.Resources>
  <StackPanel Margin="16">
    <TextBlock Text="Search winget by name" Margin="0,0,0,4"/>
    <DockPanel Margin="0,0,0,8">
      <Button Name="BtnFind" Content="Search" DockPanel.Dock="Right" Padding="12,4" Margin="6,0,0,0"/>
      <TextBox Name="FindText" Padding="4" VerticalContentAlignment="Center"/>
    </DockPanel>
    <ListBox Name="Results" Height="200" Margin="0,0,0,16">
      <ListBox.ItemTemplate>
        <DataTemplate>
          <StackPanel Margin="0,3">
            <TextBlock Text="{Binding Name}" FontWeight="SemiBold"/>
            <TextBlock Text="{Binding Detail}" FontSize="11" Foreground="{StaticResource Mute}"/>
          </StackPanel>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>
    <TextBlock Text="winget ID (filled in by the search, or type one, like Mozilla.Firefox or a Store ID like 9NKSQGP7F2NH)" TextWrapping="Wrap" Margin="0,0,0,4"/>
    <DockPanel Margin="0,0,0,12">
      <Button Name="BtnLookup" Content="Look up" DockPanel.Dock="Right" Padding="12,4" Margin="6,0,0,0"/>
      <TextBox Name="NewId" Padding="4"/>
    </DockPanel>
    <TextBlock Text="Name" Margin="0,0,0,4"/>
    <TextBox Name="NewName" Padding="4" Margin="0,0,0,12"/>
    <TextBlock Text="Category (suggested from winget; pick another or type a new one)" Margin="0,0,0,4"/>
    <ComboBox Name="NewCategory" IsEditable="True" Padding="4" Margin="0,0,0,12"/>
    <TextBlock Name="AddStatus" TextWrapping="Wrap" Foreground="{StaticResource Mute}" Margin="0,0,0,12"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
      <Button Name="BtnAddOk" Content="Add to list" Padding="14,5" IsDefault="True" Style="{StaticResource Primary}"/>
      <Button Name="BtnAddCancel" Content="Cancel" Padding="14,5" Margin="6,0,0,0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@

function Show-AddDialog {
	# Script-scope variables, so the button handlers below always find them.
	$addXaml = ConvertTo-ThemedXaml $addXamlText
	$script:addDialog = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $addXaml))
	$script:addDialog.Owner = $window
	$script:addDialog.Add_SourceInitialized({ Set-TitleBar $script:addDialog })
	$script:findText = $script:addDialog.FindName('FindText')
	$script:results = $script:addDialog.FindName('Results')
	$script:newId = $script:addDialog.FindName('NewId')
	$script:newName = $script:addDialog.FindName('NewName')
	$script:newCategory = $script:addDialog.FindName('NewCategory')
	$script:addStatus = $script:addDialog.FindName('AddStatus')
	$categories = @($apps | ForEach-Object { $_.Category }) + @($categoryHints.Keys)
	foreach ($category in ($categories | Select-Object -Unique)) {
		[void]$script:newCategory.Items.Add($category)
	}

	$script:runSearch = {
		$query = $script:findText.Text.Trim()
		if (-not $query) { $script:addStatus.Text = 'Type part of an app name first.'; return }
		$script:addStatus.Text = "Searching winget for '$query'..."
		$script:addDialog.Cursor = [Windows.Input.Cursors]::Wait
		Invoke-Repaint
		$found = @(Find-WingetPackage $query)
		$script:addDialog.Cursor = $null
		$script:results.ItemsSource = $found
		if ($found.Count -eq 0) {
			$script:addStatus.Text = "Nothing found for '$query'."
		} else {
			$script:addStatus.Text = "$($found.Count) found. Click one to fill in its details."
		}
	}
	$script:addDialog.FindName('BtnFind').Add_Click({ & $script:runSearch })
	# Enter in the search box searches instead of pressing "Add to list".
	$script:findText.Add_PreviewKeyDown({
		param($control, $e)
		if ($e.Key -eq 'Return') {
			$e.Handled = $true
			& $script:runSearch
		}
	})

	$script:results.Add_SelectionChanged({
		$item = $script:results.SelectedItem
		if ($item) { Set-FromWinget $item.Id $item.Name }
	})

	$script:addDialog.FindName('BtnLookup').Add_Click({
		$id = $script:newId.Text.Trim()
		if (-not $id) { $script:addStatus.Text = 'Type a winget ID first, or use the search above.'; return }
		Set-FromWinget $id $null
	})

	$script:addDialog.FindName('BtnAddOk').Add_Click({
		$id = $script:newId.Text.Trim()
		$name = $script:newName.Text.Trim()
		$category = $script:newCategory.Text.Trim()
		if (-not $id -or -not $name -or -not $category) {
			$script:addStatus.Text = 'Fill in the ID, the name and the category.'
			return
		}
		if ($apps | Where-Object { $_.Id -eq $id }) {
			$script:addStatus.Text = "$id is already in the list."
			return
		}
		$app = New-Object WinScriptApp
		$app.Id = $id
		$app.Name = $name
		$app.Category = $category
		$app.Args = [string[]]@()
		if ($script:installedIds -and $script:installedIds.Contains($id)) {
			$app.Installed = $true
			$app.Status = 'installed'
		} else {
			$app.IsChecked = $true
		}
		# Put it after the last app of the same category; a new category goes at the end.
		$index = -1
		for ($i = 0; $i -lt $apps.Count; $i++) { if ($apps[$i].Category -eq $category) { $index = $i } }
		if ($index -ge 0) { $apps.Insert($index + 1, $app) } else { $apps.Add($app) }
		Save-AppList
		Write-Log "Added $name ($id) to $category in apps.json."
		if ($isWebCopy) {
			# This apps.json is re-downloaded next time, so point to the repo.
			Write-Log 'This copy came from GitHub and is replaced on the next run. To keep the app, add this line to apps.json in the repo:'
			Write-Log ('  {"category":' + (ConvertTo-JsonText $category) + ',"name":' + (ConvertTo-JsonText $name) + ',"id":' + (ConvertTo-JsonText $id) + '}')
		}
		$script:addDialog.DialogResult = $true
	})

	[void]$script:addDialog.ShowDialog()
	$window.Title = "win-script - $($apps.Count) apps"
	Update-Summary
}

# --- Selection files -----------------------------------------------------------------------------
function Save-Selection {
	$ids = @($apps | Where-Object { $_.IsChecked } | ForEach-Object { $_.Id })
	if ($ids.Count -eq 0) {
		[Windows.MessageBox]::Show('Nothing is selected.', 'win-script') | Out-Null
		return
	}
	$dialog = New-Object Microsoft.Win32.SaveFileDialog
	$dialog.Filter = 'Selection (*.json)|*.json'
	$dialog.FileName = 'selection.json'
	$dialog.InitialDirectory = $selectionDir
	if ($dialog.ShowDialog($window)) {
		$text = "[`n" + (($ids | ForEach-Object { '  ' + (ConvertTo-JsonText $_) }) -join ",`n") + "`n]`n"
		[IO.File]::WriteAllText($dialog.FileName, $text, (New-Object Text.UTF8Encoding $false))
		Write-Log "Saved $($ids.Count) selected apps to $($dialog.FileName)."
	}
}

function Import-Selection {
	$dialog = New-Object Microsoft.Win32.OpenFileDialog
	$dialog.Filter = 'Selection (*.json)|*.json'
	$dialog.InitialDirectory = $selectionDir
	if (-not $dialog.ShowDialog($window)) { return }
	try {
		# Windows PowerShell returns a JSON array as one object; foreach unpacks it.
		$parsed = Get-Content $dialog.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
		$ids = @(foreach ($item in $parsed) { [string]$item })
	} catch {
		[Windows.MessageBox]::Show("Couldn't read $($dialog.FileName).", 'win-script') | Out-Null
		return
	}
	foreach ($app in $apps) { $app.IsChecked = $false }
	$missing = @()
	foreach ($id in $ids) {
		$app = $apps | Where-Object { $_.Id -eq $id } | Select-Object -First 1
		if (-not $app) { $missing += $id; continue }
		if ($app.CanSelect) { $app.IsChecked = $true }
	}
	Write-Log "Loaded $($ids.Count) apps from $($dialog.FileName)."
	if ($missing.Count -gt 0) { Write-Log ("Not in apps.json, skipped: " + ($missing -join ', ')) }
	Update-Summary
}

# --- Buttons -------------------------------------------------------------------------------------
$ui.Search.Add_TextChanged({ $view.Refresh() })

$ui.BtnAll.Add_Click({
	foreach ($app in $apps) { if ($app.CanSelect -and (Test-Visible $app)) { $app.IsChecked = $true } }
	Update-Summary
})
$ui.BtnNone.Add_Click({
	foreach ($app in $apps) { $app.IsChecked = $false }
	Update-Summary
})
$ui.BtnLoad.Add_Click({ Import-Selection })
$ui.BtnSave.Add_Click({ Save-Selection })
$ui.BtnAdd.Add_Click({ Show-AddDialog })
$ui.BtnRefresh.Add_Click({ Start-Scan })

# Category "all / none" buttons and every checkbox click land here.
$ui.AppList.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler] {
	param($control, $e)
	$source = $e.OriginalSource
	if ($source -is [Windows.Controls.Button] -and $source.Tag) {
		$group = @($apps | Where-Object { $_.Category -eq $source.Tag -and $_.CanSelect -and (Test-Visible $_) })
		$check = @($group | Where-Object { -not $_.IsChecked }).Count -gt 0
		foreach ($app in $group) { $app.IsChecked = $check }
	}
	Update-Summary
})

$ui.BtnInstall.Add_Click({
	$selected = @($apps | Where-Object { $_.IsChecked -and $_.CanSelect })
	if ($selected.Count -eq 0) {
		[Windows.MessageBox]::Show('Tick the apps you want first.', 'win-script') | Out-Null
		return
	}
	$jobs = @($selected | ForEach-Object { @{ Id = $_.Id; Name = $_.Name; Args = $_.Args } })
	foreach ($app in $selected) { $app.Status = 'queued' }
	$script:total = $jobs.Count
	$script:doneCount = 0
	$script:failedCount = 0
	Write-Log "Installing $($jobs.Count) apps."
	Start-Worker 'install' $jobs
})

$ui.BtnUpgrade.Add_Click({
	$script:total = 1
	$script:doneCount = 0
	$script:failedCount = 0
	Start-Worker 'upgrade' $null
	$ui.Progress.IsIndeterminate = $true
})

$window.Add_Closing({
	param($control, $e)
	if ($script:busy) {
		$answer = [Windows.MessageBox]::Show("winget is still working. Close anyway?`n`nThe app being installed right now may be left half-installed.", 'win-script', 'YesNo', 'Warning')
		if ($answer -ne 'Yes') { $e.Cancel = $true }
	}
})

$window.Add_ContentRendered({
	$timer.Start()
	Update-Summary
	Start-Scan
})

[void]$window.ShowDialog()
$timer.Stop()
