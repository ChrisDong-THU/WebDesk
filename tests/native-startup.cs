using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Principal;

namespace WebDesk.Native {
  // Use real Task Scheduler definitions, with all writes routed to memory.
  internal sealed class StartupTest {
    internal sealed class TaskItem {
      public string Name;
      public dynamic Definition;
      public bool Enabled = true;
    }

    internal sealed class TestFolder {
      public TaskItem item;
      public TaskItem GetTask(string name) {
        if (item == null || name != item.Name) throw new FileNotFoundException();
        return item;
      }
      public void RegisterTaskDefinition(string name, dynamic definition, int flags, string user,
                                         object password, int logonType, string acl) {
        Check(password == null && logonType == 3 && flags == (item == null ? 2 : 4), "register");
        item = new TaskItem {Name = name, Definition = definition};
      }
      public void DeleteTask(string name, int flags) { GetTask(name); item = null; }
      public IEnumerable<TaskItem> GetTasks(int flags) { if (item != null) yield return item; }
    }

    static void Check(bool condition, string message) {
      if (!condition) throw new Exception(message);
    }

    static void Main(string[] args) {
      using (var identity = WindowsIdentity.GetCurrent()) {
        string sid = identity.User.Value;
        string client = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "WebDesk Test", "WebDeskLogin.exe");
        dynamic service = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service", true));
        if (args.Length == 1 && args[0] == "--validate-only") {
          service.Connect();
          dynamic root = service.GetFolder(@"\");
          const int validateOnly = 1;
          foreach (string mode in new[] {"window", "tray"}) {
            string name = "WebDesk validation " + Guid.NewGuid().ToString("N");
            dynamic def = Startup.Definition(service, client, sid, mode);
            root.RegisterTaskDefinition(name, def, validateOnly, sid, null, 3, null);
            try {
              root.GetTask(name);
              throw new Exception("Unexpected validation result");
            } catch (FileNotFoundException) {}
          }
          Console.WriteLine("Task Scheduler validated both definitions without registration");
        }
        var folder = new TestFolder();
        Func<string, string> apply = mode => Startup.Apply(service, folder, client, sid, mode);
        Check(apply("query") == "off" && folder.item == null, "disabled by default");
        Check(apply("window") == "window", "enable");
        dynamic first = folder.item.Definition;
        Check(first.Actions[1].Path == client && first.Actions[1].Arguments == "--startup-window" &&
              first.Triggers[1].Type == 9 && first.Principal.LogonType == 3 &&
              first.Principal.RunLevel == 0 && !first.Settings.Hidden &&
              !first.Settings.DisallowStartIfOnBatteries && !first.Settings.StopIfGoingOnBatteries &&
              !first.Settings.AllowDemandStart && first.Settings.ExecutionTimeLimit == "PT0S", "definition");
        // Parse the serialized Windows schema without registering a task.
        dynamic copy = service.NewTask(0);
        copy.XmlText = first.XmlText;
        folder.item.Definition = copy;
        Check(apply("query") == "window", "round trip");
        Check(apply("tray") == "tray" && apply("query") == "tray", "tray");
        folder.item.Enabled = false;
        Check(apply("query") == "off", "disabled externally");
        Check(apply("off") == "off" && folder.item == null && apply("off") == "off", "delete");
        Check(apply("tray") == "tray", "enable again");
        Startup.RemoveInstalledTasks(folder, client + ".different");
        Check(folder.item != null, "other install retained");
        folder.item.Definition.Actions[1].Arguments = "--unknown";
        Check(apply("off") == null && apply("window") == null, "reject foreign arguments");
        Startup.RemoveInstalledTasks(folder, client);
        Check(folder.item != null, "foreign action retained");
        folder.item.Definition.Actions[1].Arguments = "--startup-tray";
        Startup.RemoveInstalledTasks(folder, client);
        Check(folder.item == null, "uninstall");
        Console.WriteLine("Windows startup settings passed");
      }
    }
  }
}
