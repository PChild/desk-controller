Option Explicit

Dim shell
Dim fileSystem
Dim scriptDirectory
Dim agentPath
Dim command

Set shell = CreateObject("WScript.Shell")
Set fileSystem = CreateObject("Scripting.FileSystemObject")

scriptDirectory = fileSystem.GetParentFolderName(WScript.ScriptFullName)
agentPath = fileSystem.BuildPath(scriptDirectory, "movie_mode_agent.ps1")

command = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & agentPath & """"

' Window style 0 launches PowerShell without creating a visible console.
shell.Run command, 0, False
