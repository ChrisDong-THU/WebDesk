using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Microsoft.Win32;

namespace WebDesk.Native {
  // Runs only when the local settings panel is opened or the app is removed.
  // The scheduler is authoritative. There is no password or second enable flag.
  internal static class Startup {
    const string AppId = "{FC577D56-9519-4807-887C-BAE813CB83BD}";
    const string Source = "WebDesk " + AppId;
    const string Prefix = "WebDesk at logon - ";
    const int InteractiveToken = 3, LogonTrigger = 9, ExecAction = 0;
    const int CreateTask = 2, UpdateTask = 4;
    const string AppKey = @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\" + AppId + "_is1";

    [DllImport("user32.dll")] static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);

    static string Client {
      get {
        var dir = new DirectoryInfo(AppDomain.CurrentDomain.BaseDirectory);
        return Path.Combine(dir.Parent.FullName, "WebDeskLogin.exe");
      }
    }

    static bool IsInstalled(string client) {
      string dir = Registry.GetValue(AppKey, "InstallLocation", null) as string;
      return !String.IsNullOrWhiteSpace(dir) && client.IndexOf('%') < 0 &&
          String.Equals(Path.GetFullPath(Path.Combine(dir, "WebDeskLogin.exe")), client,
                        StringComparison.OrdinalIgnoreCase) && File.Exists(client);
    }

    static bool IsShellUser(WindowsIdentity identity) {
      uint pid;
      if (GetWindowThreadProcessId(GetShellWindow(), out pid) == 0) return false;
      IntPtr shell = Win32.OpenProcess(0x1000, false, pid);
      if (shell == IntPtr.Zero) return false;
      try {
        IntPtr token;
        if (!Win32.OpenProcessToken(shell, 8, out token)) return false;
        try {
          using (var user = new WindowsIdentity(token)) return identity.User.Equals(user.User);
        } finally { Win32.CloseHandle(token); }
      } finally { Win32.CloseHandle(shell); }
    }

    static dynamic Connect() {
      dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service", true));
      service.Connect();
      return service;
    }

    internal static dynamic Definition(dynamic service, string client, string sid, string mode) {
      if (mode != "window" && mode != "tray") throw new ArgumentException("Invalid startup mode");
      dynamic task = service.NewTask(0);
      task.RegistrationInfo.Source = Source;
      task.RegistrationInfo.Author = "WebDesk";
      task.RegistrationInfo.Description = "Open WebDesk when this user signs in. Manage in WebDesk settings.";
      task.Principal.UserId = sid;
      task.Principal.LogonType = InteractiveToken;
      task.Principal.RunLevel = 0; // Ordinary user token. The tray needs no elevation.
      task.Settings.AllowDemandStart = false;
      task.Settings.DisallowStartIfOnBatteries = false;
      task.Settings.StopIfGoingOnBatteries = false;
      task.Settings.ExecutionTimeLimit = "PT0S";
      dynamic trigger = task.Triggers.Create(LogonTrigger);
      trigger.UserId = sid;
      dynamic action = task.Actions.Create(ExecAction);
      action.Path = client;
      action.Arguments = "--startup-" + mode;
      action.WorkingDirectory = Path.GetDirectoryName(client);
      return task;
    }

    static dynamic Find(dynamic folder, string name) {
      try { return folder.GetTask(name); }
      catch (COMException e) {
        if (e.ErrorCode == unchecked((int)0x80070002) || e.ErrorCode == unchecked((int)0x80070003))
          return null;
        throw;
      }
      catch (FileNotFoundException) { return null; }
    }

    static bool SameUser(string id, string sid) {
      if (String.IsNullOrEmpty(id)) return false;
      if (id == sid) return true;
      try { return new NTAccount(id).Translate(typeof(SecurityIdentifier)).Value == sid; }
      catch (IdentityNotMappedException) { return false; }
    }

    // Reject collisions rather than adopting, updating or deleting another task.
    internal static string Mode(dynamic registered, string client, string sid) {
      if (registered == null) return "off";
      dynamic task = registered.Definition;
      if (task.RegistrationInfo.Source != Source || task.Actions.Count != 1 ||
          task.Triggers.Count != 1 || task.Actions[1].Type != ExecAction ||
          task.Principal.RunLevel != 0 || task.Principal.LogonType != InteractiveToken ||
          task.Triggers[1].Type != LogonTrigger ||
          !SameUser((string)task.Principal.UserId, sid) ||
          !SameUser((string)task.Triggers[1].UserId, sid) ||
          !String.Equals((string)task.Actions[1].Path, client, StringComparison.OrdinalIgnoreCase))
        return null;
      string args = task.Actions[1].Arguments;
      if (args != "--startup-tray" && args != "--startup-window") return null;
      if (!registered.Enabled || !task.Triggers[1].Enabled) return "off";
      return args == "--startup-tray" ? "tray" : "window";
    }

    internal static string Apply(dynamic service, dynamic folder, string client, string sid, string request) {
      string name = Prefix + sid;
      dynamic existing = Find(folder, name);
      string current = Mode(existing, client, sid);
      if (current == null || request == "query") return current;
      if (request == "off") {
        if (existing != null) folder.DeleteTask(name, 0);
      } else {
        dynamic definition = Definition(service, client, sid, request);
        int flags = existing == null ? CreateTask : UpdateTask;
        folder.RegisterTaskDefinition(name, definition, flags, sid, null, InteractiveToken, null);
      }
      return Mode(Find(folder, name), client, sid);
    }

    internal static int Run(string request) {
      if (request != "query" && request != "off" && request != "window" && request != "tray")
        return 2;
      string client = Client;
      if (!IsInstalled(client)) return 3;
      using (var identity = WindowsIdentity.GetCurrent()) {
        if (!new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator) ||
            !IsShellUser(identity)) return 4;
        dynamic service = Connect();
        string mode = Apply(service, service.GetFolder(@"\"), client, identity.User.Value, request);
        if (mode == null) return 5;
        Console.WriteLine(mode);
        return 0;
      }
    }

    internal static void RemoveInstalledTasks(dynamic folder, string client) {
      var remove = new List<string>();
      foreach (dynamic item in folder.GetTasks(0)) {
        string name = item.Name;
        if (!name.StartsWith(Prefix + "S-1-", StringComparison.Ordinal)) continue;
        string sid = name.Substring(Prefix.Length);
        if (Mode(item, client, sid) != null) remove.Add(name);
      }
      foreach (string name in remove) folder.DeleteTask(name, 0);
    }

    internal static void Uninstall() {
      RemoveInstalledTasks(Connect().GetFolder(@"\"), Client);
    }
  }
}
