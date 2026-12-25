// Stands in for adb.exe and scrcpy.exe in the tests. What it does comes from files
// beside it: devices.txt and shot.bin for adb, mode.txt for scrcpy.
using System;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Windows.Forms;

// A real top-level window, so it can be closed the way scrcpy's is, but off every
// screen and without a taskbar button.
class OffScreen : Form {
  public OffScreen() {
    StartPosition = FormStartPosition.Manual;
    Location = new Point(-31000, -31000);
  }
  protected override CreateParams CreateParams {
    get { var c = base.CreateParams; c.ExStyle = (c.ExStyle | 0x80) & ~0x40000; return c; }
  }
}

static class Fake {
  static readonly string Dir = AppDomain.CurrentDomain.BaseDirectory;

  [STAThread]
  static int Main(string[] args) {
    bool adb = AppDomain.CurrentDomain.FriendlyName.StartsWith("adb", StringComparison.OrdinalIgnoreCase);
    File.AppendAllText(Path.Combine(Dir, adb ? "adb.calls" : "scrcpy.calls"), string.Join("|", args) + "\r\n");
    return adb ? Adb(args) : Scrcpy(args);
  }

  static int Adb(string[] args) {
    string devices = File.ReadAllText(Path.Combine(Dir, "devices.txt"));
    if (devices.Contains("broken")) { Console.Error.WriteLine("adb: failed to start daemon"); return 1; }
    if (args[0] == "devices") Console.Write(devices);
    if (Array.IndexOf(args, "screencap") >= 0) {
      var png = File.ReadAllBytes(Path.Combine(Dir, "shot.bin"));
      using (var o = Console.OpenStandardOutput()) {
        // A phone with two displays warns on stderr, which exec-out merges into stdout.
        if (Array.IndexOf(args, "2>/dev/null") < 0) {
          var w = System.Text.Encoding.ASCII.GetBytes("[Warning] Multiple displays were found\n");
          o.Write(w, 0, w.Length);
        }
        o.Write(png, 0, png.Length);
      }
    }
    return 0;
  }

  static int Scrcpy(string[] args) {
    string mode = File.ReadAllText(Path.Combine(Dir, "mode.txt")).Trim();
    if (mode == "fail") {
      Console.Error.WriteLine("ERROR: Could not find any ADB device");
      Console.Error.WriteLine("ERROR: Server connection failed");
      return 1;
    }
    if (mode == "slow") Thread.Sleep(2500);
    int at = Array.IndexOf(args, "--record");
    string file = at < 0 ? null : args[at + 1];
    if (mode == "full") {
      File.WriteAllText(file, new string('x', 4096));
      Console.Error.WriteLine("ERROR: No space left");
      return 1;
    }
    int code = 0;
    var f = new OffScreen();
    if (file != null) {
      File.WriteAllText(file, "");                        // unfinished until a clean close
      f.FormClosed += (s, e) => File.WriteAllText(file, new string('x', 4096));
    }
    if (mode == "unplug") {
      var t = new System.Windows.Forms.Timer { Interval = 800 };
      t.Tick += (s, e) => { code = 2; f.Close(); };
      t.Start();
    }
    Application.Run(f);
    return code;
  }
}
