// Stands in for rclone.exe and MEGAclient.exe in the Windows tests, and behaves
// like the two .sh files next to it.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

// Without this, .NET Framework refuses paths longer than 260 characters.
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.6.2")]

static class StandIn
{
    static readonly string Root = Environment.GetEnvironmentVariable("STANDIN_ROOT");
    static readonly string Rclone = Environment.GetEnvironmentVariable("STANDIN_RCLONE");
    static readonly string Password = Environment.GetEnvironmentVariable("STANDIN_PASSWORD");

    static int Main(string[] args)
    {
        Console.OutputEncoding = new UTF8Encoding(false);
        string self = Path.GetFileNameWithoutExtension(Process.GetCurrentProcess().MainModule.FileName);
        return self.Equals("rclone", StringComparison.OrdinalIgnoreCase) ? RunRclone(args) : RunMegaCmd(args);
    }

    static int Fail(string message, int code)
    {
        Console.Error.WriteLine(message);
        return code;
    }

    static string Quote(string value)
    {
        string text = Regex.Replace(value, "(\\\\*)\"", "$1$1\\\"");
        return "\"" + Regex.Replace(text, "(\\\\+)\\z", "$1$1") + "\"";
    }

    static ProcessStartInfo Command(string file, IEnumerable<string> args)
    {
        return new ProcessStartInfo(file, string.Join(" ", args.Select(Quote))) { UseShellExecute = false };
    }

    static int Forward(IEnumerable<string> args)
    {
        using (Process process = Process.Start(Command(Rclone, args)))
        {
            process.WaitForExit();
            return process.ExitCode;
        }
    }

    static string Reveal(string value)
    {
        ProcessStartInfo info = Command(Rclone, new[] { "reveal", "--", value });
        info.RedirectStandardOutput = true;
        info.RedirectStandardError = true;
        info.StandardOutputEncoding = Encoding.UTF8;
        using (Process process = Process.Start(info))
        {
            string text = process.StandardOutput.ReadToEnd();
            process.WaitForExit();
            return text.TrimEnd('\r', '\n');
        }
    }

    static string Map(string value)
    {
        Match match = Regex.Match(value, "^(Mega[0-9]*):(.*)$", RegexOptions.Singleline);
        if (!match.Success) return value;
        return Path.Combine(Root, match.Groups[1].Value) + "\\" + match.Groups[2].Value.Replace('/', '\\');
    }

    static string Saved(string remote, string key)
    {
        string section = "";
        foreach (string line in File.ReadAllLines(Environment.GetEnvironmentVariable("RCLONE_CONFIG")))
        {
            if (line.StartsWith("[")) section = line.Trim('[', ']');
            else if (section == remote && line.StartsWith(key + " = ")) return line.Substring(key.Length + 3);
        }
        return "";
    }

    static long BytesIn(string folder)
    {
        return new DirectoryInfo(folder).GetFiles("*", SearchOption.AllDirectories).Sum(f => f.Length);
    }

    static string LettersOf(string path)
    {
        return Regex.Replace(Path.GetFileName(path.TrimEnd('\\')), "[^A-Za-z0-9]", "");
    }

    static int RunRclone(string[] args)
    {
        if (new[] { "config", "listremotes", "reveal", "obscure" }.Contains(args[0])) return Forward(args);

        bool hard = args.Contains("--mega-hard-delete");
        string target = args.LastOrDefault(a => Regex.IsMatch(a, "^Mega[0-9]*:")) ?? ":";
        string remote = target.Substring(0, target.IndexOf(':'));
        string path = Map(target);
        string bin = Path.Combine(Root, "bin-" + remote);
        string drive = Path.Combine(Root, remote);

        switch (args[0])
        {
            case "about":
                if (Reveal(Saved(remote, "pass")) != Password) return Fail("login failed", 1);
                Directory.CreateDirectory(drive);
                Directory.CreateDirectory(bin);
                long total = long.Parse(Environment.GetEnvironmentVariable("STANDIN_TOTAL"));
                long used = BytesIn(drive) + BytesIn(bin);
                Console.WriteLine("{{\"total\": {0}, \"used\": {1}, \"free\": {2}}}", total, used, total - used);
                return 0;
            case "link":
                if (!File.Exists(@"\\?\" + path) || path.Contains("nolink")) return Fail("no link", 1);
                Console.WriteLine("https://mega.nz/file/" + LettersOf(path) + "#key");
                return 0;
            case "cleanup":
                Directory.Delete(bin, true);
                Directory.CreateDirectory(bin);
                return 0;
            case "purge":
            case "deletefile":
                bool folder = Directory.Exists(path);
                if ((!folder && !File.Exists(path)) || path.Contains("locked")) return Fail("could not delete", 1);
                string binned = Path.Combine(bin, Path.GetFileName(path));
                if (hard && folder) Directory.Delete(path, true);
                else if (hard) File.Delete(path);
                else if (folder) Directory.Move(path, binned);
                else File.Move(path, binned);
                return 0;
            case "lsf":
                if (!args.Contains("ip")) break;
                foreach (string item in Directory.GetDirectories(path))
                    Console.WriteLine("id" + LettersOf(item) + "\t" + Path.GetFileName(item) + "/");
                return 0;
        }
        return Forward(args.Where(a => a != "--mega-hard-delete").Select(Map));
    }

    static void CopyInto(string source, string folder)
    {
        string target = Path.Combine(folder, Path.GetFileName(source));
        if (!Directory.Exists(source))
        {
            File.Copy(source, target, true);
            return;
        }
        Directory.CreateDirectory(target);
        foreach (string item in Directory.GetFileSystemEntries(source)) CopyInto(item, target);
    }

    static int RunMegaCmd(string[] args)
    {
        string user = Path.Combine(Root, "megacmd-user");
        string shared = Path.Combine(Root, "megacmd-shared");
        const string link = "https://mega.nz/folder/AbC_1-2#kEy_3-4";

        // Like the real client, leave a child behind that keeps the output pipes open.
        if (Environment.GetEnvironmentVariable("STANDIN_BACKGROUND") == "1")
            Process.Start(Command("ping.exe", new[] { "-n", "9", "127.0.0.1" }));

        switch (args[0])
        {
            case "whoami":
                if (!File.Exists(user)) return Fail("Not logged in.", 57);
                Console.WriteLine("Account e-mail: " + File.ReadAllText(user));
                return 0;
            case "logout":
                File.Delete(user);
                return 0;
            case "login":
                if (args[2] != Password) return Fail("Login failed", 9);
                File.WriteAllText(user, args[1]);
                return 0;
            case "put":
                string target = Path.Combine(Root, "Mega") + args.Last().Replace('/', '\\');
                foreach (string item in args.Skip(2).Take(args.Length - 3)) CopyInto(item, target);
                return 0;
            case "export":
                if (args[1] != "-a")
                {
                    Console.WriteLine(args[1] + " (folder, shared as exported permanent folder link: " + link + ")");
                    return 0;
                }
                if (!Directory.Exists(Path.Combine(Root, "Mega") + args[2].Replace('/', '\\'))) return Fail("Nodes not found: " + args[2], 53);
                if (File.Exists(shared) && File.ReadAllLines(shared).Contains(args[2]))
                    return Fail(args[2] + " is already exported. Use -d to delete it", 54);
                File.AppendAllText(shared, args[2] + "\n");
                Console.WriteLine("Exported " + args[2] + ": " + link);
                return 0;
        }
        return 1;
    }
}
