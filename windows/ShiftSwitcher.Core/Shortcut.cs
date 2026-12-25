namespace ShiftSwitcher.Core;

// Win32 virtual key and MOD_* flags. A bare key must never be reserved globally.
public readonly record struct Shortcut(int Key, int Modifiers)
{
    public static Shortcut DoubleShift => new(16, 0);
    public static Shortcut Undo => new(90, 3);
    public static Shortcut Character => new(190, 3);
    public static readonly int[] Keys = [32, 190, .. Enumerable.Range(65, 26), .. Enumerable.Range(48, 10)];
    public static readonly int[] Chords = [3, 6, 5, 7];
    public bool Valid(int action) => action is >= 0 and <= 2 &&
        (this == DoubleShift ? action == 0 : this == default ? action != 0 : Keys.Contains(Key) && Chords.Contains(Modifiers));
    public bool Matches(int key, bool control, bool alt, bool shift, bool windows) =>
        !windows && Key == key && Modifiers != 0 && Modifiers == ((control ? 2 : 0) | (alt ? 1 : 0) | (shift ? 4 : 0));
    public static bool QuickUndo(bool enabled, int key, bool shift, bool otherModifier, bool repeated) =>
        enabled && key == 8 && shift && !otherModifier && !repeated;
    public override string ToString()
    {
        if (this == DoubleShift) return "Shift × 2";
        if (this == default) return "Выключено";
        var prefix = Modifiers switch { 3 => "Ctrl + Alt", 6 => "Ctrl + Shift", 5 => "Alt + Shift", _ => "Ctrl + Alt + Shift" };
        return prefix + " + " + (Key switch { 32 => "Пробел", 190 => ".", _ => ((char)Key).ToString() });
    }
}
