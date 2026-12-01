Option Explicit

Dim shell, fso, scriptDir, launcher, monitorScript
Dim desktop, shortcutName, shortcutPath, shortcut

Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
launcher = fso.BuildPath(scriptDir, "start-memory-monitor.vbs")
monitorScript = fso.BuildPath(scriptDir, "WindowsMemoryMonitor.ps1")

If Not fso.FileExists(launcher) Or Not fso.FileExists(monitorScript) Then
    MsgBox "Monitor files were not found. Keep this file with start-memory-monitor.vbs and WindowsMemoryMonitor.ps1." & vbCrLf & vbCrLf & scriptDir, vbExclamation, "Windows Memory Monitor"
    WScript.Quit 1
End If

' Build the Chinese name from Unicode codes so the VBS source stays encoding-safe.
shortcutName = ChrW(&H5185) & ChrW(&H5B58) & ChrW(&H7BA1) & ChrW(&H5BB6)
desktop = shell.SpecialFolders("Desktop")
shortcutPath = fso.BuildPath(desktop, shortcutName & ".lnk")

Set shortcut = shell.CreateShortcut(shortcutPath)
shortcut.TargetPath = shell.ExpandEnvironmentStrings("%WINDIR%\System32\wscript.exe")
shortcut.Arguments = """" & launcher & """"
shortcut.WorkingDirectory = scriptDir
shortcut.Description = "Monitor CPU and memory and run safe cleanup"
shortcut.IconLocation = shell.ExpandEnvironmentStrings("%SystemRoot%\System32\imageres.dll") & ",15"
shortcut.WindowStyle = 1
shortcut.Save
