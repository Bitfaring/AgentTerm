<#
.SYNOPSIS
Names the places of a crash report: "1a2b3c.4d5e6f", as crash.txt and the reports have them.

.DESCRIPTION
    crash-place.ps1 -Program <folder>\AgentTerm.exe -At 1a2b3c.4d5e6f

The program is that of the release it crashed in, with its AgentTerm.pdb beside it.
#>
param(
    [Parameter(Mandatory)] [string]$Program,
    [Parameter(Mandatory)] [string]$At
)
$ErrorActionPreference = "Stop"
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class Symbols {
    [DllImport("dbghelp.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool SymInitializeW(IntPtr process, string path, bool invade);
    [DllImport("dbghelp.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern ulong SymLoadModuleExW(IntPtr process, IntPtr file, string image, string name, ulong start, uint size, IntPtr data, uint flags);
    [DllImport("dbghelp.dll", SetLastError = true)] static extern bool SymFromAddrW(IntPtr process, ulong address, out ulong past, IntPtr symbol);
    [DllImport("dbghelp.dll", SetLastError = true)] static extern bool SymGetLineFromAddrW64(IntPtr process, ulong address, out uint past, IntPtr line);
    [DllImport("dbghelp.dll")] static extern uint SymSetOptions(uint options);
    static readonly IntPtr process = new IntPtr(1);
    const ulong Start = 0x140000000;
    public static void Open(string program) {
        SymSetOptions(0x12); // lines, and names as in the source
        if (!SymInitializeW(process, System.IO.Path.GetDirectoryName(program), false)) throw new System.ComponentModel.Win32Exception();
        if (SymLoadModuleExW(process, IntPtr.Zero, program, null, Start, 0, IntPtr.Zero, 0) == 0) throw new System.ComponentModel.Win32Exception();
    }
    public static string Name(ulong offset) {
        const int head = 88, longest = 1000;
        IntPtr memory = Marshal.AllocHGlobal(head + longest * 2);
        try {
            Marshal.Copy(new byte[head + longest * 2], 0, memory, head + longest * 2);
            Marshal.WriteInt32(memory, 0, head);
            Marshal.WriteInt32(memory, 80, longest);
            ulong past; uint pastLine;
            string name = SymFromAddrW(process, Start + offset, out past, memory) ? Marshal.PtrToStringUni(memory + 84) : "?";
            Marshal.WriteInt32(memory, 0, 40);
            if (SymGetLineFromAddrW64(process, Start + offset, out pastLine, memory))
                name += "  " + Marshal.PtrToStringUni(Marshal.ReadIntPtr(memory, 24)) + ":" + Marshal.ReadInt32(memory, 16);
            return name;
        } finally { Marshal.FreeHGlobal(memory); }
    }
}
"@
[Symbols]::Open((Resolve-Path -LiteralPath $Program).Path)
$isFirst = $true
foreach ($place in $At.Split(".")) {
    $offset = [Convert]::ToUInt64($place, 16)
    # A caller is noted by where it goes on, which is after the call.
    if (-not $isFirst) { $offset-- }
    $isFirst = $false
    "{0,8}  {1}" -f $place, [Symbols]::Name($offset)
}
