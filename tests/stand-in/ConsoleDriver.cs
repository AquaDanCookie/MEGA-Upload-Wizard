// Runs a program in a console of its own and types into it like a person would.
// Usage: ConsoleDriver.exe <steps file> <screen file> <program> <arguments>
// Each line of the steps file is the prompt to wait for, a tab, and the answer.
// The screen file gets a copy of the screen from before every answer.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

static class ConsoleDriver
{
    [StructLayout(LayoutKind.Sequential)]
    struct Coord { public short X; public short Y; }

    [StructLayout(LayoutKind.Sequential)]
    struct BufferInfo
    {
        public Coord Size; public Coord Cursor; public short Attributes;
        public short Left; public short Top; public short Right; public short Bottom;
        public Coord Largest;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct KeyRecord
    {
        public short EventType; public short Padding;
        public int KeyDown; public short Repeat; public short KeyCode; public short ScanCode;
        public char Letter; public int ControlState;
    }

    [DllImport("kernel32.dll")] static extern bool FreeConsole();
    [DllImport("kernel32.dll")] static extern bool AttachConsole(int processId);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
    [DllImport("kernel32.dll")] static extern bool GetConsoleScreenBufferInfo(IntPtr console, out BufferInfo info);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool ReadConsoleOutputCharacterW(IntPtr console, StringBuilder text, int length, Coord start, out int read);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool WriteConsoleInputW(IntPtr console, KeyRecord[] keys, int length, out int written);

    static IntPtr screen;
    static IntPtr keyboard;

    static string ReadScreen()
    {
        BufferInfo info;
        if (!GetConsoleScreenBufferInfo(screen, out info)) return "";
        StringBuilder all = new StringBuilder();
        for (short row = 0; row <= info.Cursor.Y; row++)
        {
            StringBuilder line = new StringBuilder(info.Size.X + 1);
            int read;
            ReadConsoleOutputCharacterW(screen, line, info.Size.X, new Coord { X = 0, Y = row }, out read);
            all.Append(line.ToString().TrimEnd()).Append('\n');
        }
        return all.ToString().TrimEnd();
    }

    static void Type(string text)
    {
        foreach (char letter in text + "\r")
        {
            KeyRecord down = new KeyRecord { EventType = 1, KeyDown = 1, Repeat = 1, Letter = letter };
            if (letter == '\r') down.KeyCode = 13;
            KeyRecord up = down;
            up.KeyDown = 0;
            int written;
            WriteConsoleInputW(keyboard, new[] { down, up }, 2, out written);
        }
    }

    static int Main(string[] args)
    {
        ProcessStartInfo info = new ProcessStartInfo(args[2], args[3]) { UseShellExecute = true };
        Process process = Process.Start(info);
        FreeConsole();
        for (int i = 0; i < 100 && !AttachConsole(process.Id); i++) Thread.Sleep(100);
        screen = CreateFile("CONOUT$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        keyboard = CreateFile("CONIN$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);

        string text = "";
        StringBuilder seen = new StringBuilder();
        int code = 0;
        foreach (string step in File.ReadAllLines(args[0], Encoding.UTF8))
        {
            string[] parts = step.Split('\t');
            Stopwatch clock = Stopwatch.StartNew();
            while (!(text = ReadScreen()).EndsWith(parts[0]) && clock.Elapsed.TotalSeconds < 60 && !process.HasExited) Thread.Sleep(100);
            if (!text.EndsWith(parts[0]))
            {
                text += "\n[no prompt: " + parts[0] + "]";
                code = 1000;
                break;
            }
            seen.Append(text).Append("\n\n");
            Type(parts[1]);
        }
        File.WriteAllText(args[1], seen + text, new UTF8Encoding(false));
        if (code == 0 && process.WaitForExit(30000)) return process.ExitCode;
        if (!process.HasExited) process.Kill();
        return 1000;
    }
}
