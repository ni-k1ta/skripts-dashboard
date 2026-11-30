' Starts Scripts Dashboard without a console window.
' Any arguments (e.g. -Minimized) are passed through to ScriptsDashboard.ps1.
Option Explicit
Dim shell, fso, dir, cmd, i
Set shell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File """ & dir & "\ScriptsDashboard.ps1"""
For i = 0 To WScript.Arguments.Count - 1
    cmd = cmd & " " & WScript.Arguments(i)
Next
shell.Run cmd, 0, False
