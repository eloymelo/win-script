#Requires -RunAsAdministrator

$apps = @(
	# Browsers
	"Google.Chrome",
	"Brave.Brave",
	"Mozilla.Firefox",
	"Microsoft.Edge",

	# Communication
	"9NKSQGP7F2NH", # WhatsApp
	"Discord.Discord",
	"Proton.ProtonMail",

	# Security & Privacy
	"Proton.ProtonPass",
	"Proton.ProtonVPN",
	"Cloudflare.Warp",

	# Cloud Storage
	"Proton.ProtonDrive",
	"ente-io.photos-desktop",

	# Gaming
	"Valve.Steam",
	"ElectronicArts.EADesktop",
	"Ubisoft.Connect",
	"ParadoxInteractive.ParadoxLauncher",
	"NexusMods.Vortex",
	"Blizzard.BattleNet",
	"Parsec.Parsec",

	# Development
	"Microsoft.VisualStudioCode",
	"9MSVKQC78PK6", # Debian (WSL)
	"Python.Launcher",
	"Python.Python.3.9",
	"Oracle.JavaRuntimeEnvironment",
	"OpenJS.NodeJS",
	"Microsoft.WindowsTerminal",
	"Git.Git",
	"Microsoft.PowerShell",
	"JanDeDobbeleer.OhMyPosh",
	"Anthropic.Claude",
	"Ollama.Ollama",

	# Productivity
	"TheDocumentFoundation.LibreOffice",
	"PDFgear.PDFgear",
	"Notepad++.Notepad++",
	"Obsidian.Obsidian",

	# Media & Entertainment
	"VideoLAN.VLC",
	"OBSProject.OBSStudio",
	"Spotify.Spotify",
	"9NMS233VM4Z9", # Amazon Music
	"Audacity.Audacity",
	"HandBrake.HandBrake",

	# Creative Tools
	"GIMP.GIMP.3",
	"BlenderFoundation.Blender",
	"Upscayl.Upscayl",

	# File Management
	"7zip.7zip",
	"M2Team.NanaZip",
	"RARLab.WinRAR",
	"qBittorrent.qBittorrent",
	"SoftDeluxe.FreeDownloadManager",
	"AdrienAllard.FileConverter",

	# System Monitoring
	"ALCPU.CoreTemp",
	"CPUID.HWMonitor",
	"CPUID.CPU-Z",
	"TechPowerUp.GPU-Z",
	"CrystalDewWorld.CrystalDiskInfo",

	# System Tools
	"9P8LTPGCBZXD", # Wintoys
	"MartiCliment.UniGetUI",
	"Chocolatey.Chocolatey",
	"Eassos.DiskGenius",
	"MiniTool.PartitionWizard.Free",
	"IObit.IObitUnlocker",

	# Customization
	"9PF4KZ2VN4W9", # TranslucentTB
	"Nilesoft.Shell",
	"StartIsBack.StartAllBack",
	"FxSound.FxSound",

	# Hardware & Drivers
	"Corsair.iCUE.5",
	"Logitech.OptionsPlus",
	"Logitech.GHUB",
	"Logitech.LogiTune",
	"Wacom.WacomTabletDriver",
	"Nvidia.PhysX",

	# Utilities
	"Starpine.Screenbox",
	"9N7JSXC1SJK6", # Blip Transfer
	"9WZDNCRFJ3PR", # Windows Clock
	"9WZDNCRFJBBG", # Windows Voice Recorder
	"Nickvision.Parabolic",
	"LocalSend.LocalSend",
	"Famatech.RadminVPN",

	# System Dependencies
	"Microsoft.AppInstaller",
	"Microsoft.DotNet.DesktopRuntime.6",
	"Microsoft.DotNet.DesktopRuntime.8",
	"Microsoft.ServerSpeechPlatformRuntime",
	"Microsoft.VCLibs.Desktop.14",
	"Microsoft.VCRedist.2005.x86",
	"Microsoft.VCRedist.2008.x64",
	"Microsoft.VCRedist.2008.x86",
	"Microsoft.VCRedist.2010.x64",
	"Microsoft.VCRedist.2010.x86",
	"Microsoft.VCRedist.2012.x64",
	"Microsoft.VCRedist.2012.x86",
	"Microsoft.VCRedist.2013.x64",
	"Microsoft.VCRedist.2013.x86",
	"Microsoft.VCRedist.2015+.x64",
	"Microsoft.VCRedist.2015+.x86",
	"Microsoft.VSTOR"
)

$total = $apps.Count
$counter = 0

foreach ($app in $apps) {
	$counter++
	Write-Host "[$counter/$total] Installing $app..." -ForegroundColor Cyan
	
	try {
		# Special case for Battle.net (Requires custom location)
		if ($app -eq "Blizzard.BattleNet") {
			winget install $app --silent --accept-package-agreements --accept-source-agreements --location "C:\Program Files (x86)\Battle.net"
		} else {
			winget install $app --silent --accept-package-agreements --accept-source-agreements
		}

		Write-Host "[$counter/$total] $app installed successfully." -ForegroundColor Green
	}
	catch {
		Write-Host "[$counter/$total] Failed to install $app." -ForegroundColor Red
	}
}

Write-Host ""
Write-Host "✅ Installation complete! $total packages processed." -ForegroundColor Cyan
