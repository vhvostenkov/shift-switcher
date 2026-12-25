using Shortcut = ShiftSwitcher.Core.Shortcut;
using System.Diagnostics;
using System.IO;
using System.Text.Json;
using ShiftSwitcher.Core;

namespace ShiftSwitcher.Windows;

internal sealed class Settings
{
    public bool QuickUndo { get; set; } = true;
    public Shortcut[] Shortcuts { get; set; } = [Shortcut.DoubleShift, Shortcut.Undo, Shortcut.Character];
    public bool AutomaticUpdates { get; set; } = true;
    internal static readonly string FilePath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VHVost", "ShiftSwitcher", "settings.json");
    public bool Automatic { get; set; }
    public bool CorrectWhileTyping { get; set; } = true;
    internal bool ProtectsPrefix(string text) => IgnoredWords.Any(w => w.StartsWith(text, StringComparison.OrdinalIgnoreCase))
        || KnownWords.Any(w => w.StartsWith(text, StringComparison.OrdinalIgnoreCase));
    public HashSet<string> KnownWords { get; set; } = [];
    public HashSet<string> IgnoredWords { get; set; } = [];
    internal static Settings Load()
    {
        try
        {
            var value = JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new();
            if (value.Shortcuts is not { Length: 3 } || value.Shortcuts.Where((key, index) => !key.Valid(index)).Any())
                value.Shortcuts = new Settings().Shortcuts;
            value.KnownWords ??= []; value.IgnoredWords ??= []; return value;
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException) { return new(); }
    }
    internal void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        var temporary = FilePath + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(this));
        File.Move(temporary, FilePath, true);
    }
    internal bool ValidKnown(string word) => KnownWords.Contains(word.ToLowerInvariant());
}

internal sealed class Engine : IDisposable
{
    private sealed record Edit(FieldTarget Target, string Before, string Expected, TextSpan Range,
        TextSpan OriginalSelection, string Source, long Generation);
    private sealed record Protection(FieldTarget Target, string Prefix, int End);
    private readonly Settings settings;
    private readonly Func<bool> hasPro;
    private readonly Spelling spelling = new();
    private readonly DoubleShift detector = new();
    private readonly System.Windows.Forms.Timer idle = new();
    private readonly System.Windows.Forms.Timer commandTimer = new() { Interval = 15 };
    private Action? command;
    private FieldTarget? commandTarget;
    private long commandGeneration;
    private int commandAttempts;
    private FieldTarget? pending;
    private FieldState? settled;
    private bool afterSpace, hasBoundary;
    private string? typingLanguage;
    private long backspaceUntil;
    private Edit? deleting;
    private int attempts;
    private long generation;
    private Edit? edit;
    private Protection? protection;
    private static readonly HashSet<string> Protected = new(StringComparer.OrdinalIgnoreCase) { "keepass", "keepassxc", "1password", "bitwarden", "credentialuibroker", "logonui" };
    private static readonly HashSet<string> ManualOnly = new(StringComparer.OrdinalIgnoreCase) { "cmd", "powershell", "pwsh", "windowsterminal", "code", "devenv", "rider64", "idea64", "mintty" };
    internal bool Paused { get; private set; }
    internal bool DictionaryReady => spelling.Ready;
    private readonly Hotkeys hotkeys;
    internal event Action<string>? Status;

    internal Engine(Settings settings, Func<bool> hasPro, Hotkeys hotkeys)
    {
        this.settings = settings; this.hasPro = hasPro; this.hotkeys = hotkeys;
        idle.Tick += (_, _) => Idle();
        commandTimer.Tick += (_, _) => RunCommand();
    }
    private void Report(string text) => Status?.Invoke(text);
    internal void Cancel() { generation++; detector.Reset(); idle.Stop(); commandTimer.Stop(); command = null; pending = null; settled = null; deleting = null; }
    internal void Pause() { Paused = !Paused; Cancel(); Report(Paused ? "На паузе" : "Готов к работе"); }
    private static bool Permitted(FieldTarget target, bool automatic)
    {
        try
        {
            using var process = Process.GetProcessById(target.Process);
            return !Protected.Contains(process.ProcessName) && (!automatic || !ManualOnly.Contains(process.ProcessName));
        }
        catch (ArgumentException) { return false; }
    }
    internal void OnKey(KeyEvent input)
    {
        if (Paused) return;
        var modifiers = input.Control || input.Alt || input.Windows;
        if (input.Key is 16 or 160 or 161)
        {
            if (hotkeys[0] == Shortcut.DoubleShift && detector.Shift(input.Key, input.Down, input.Time, modifiers))
            { generation++; idle.Stop(); pending = null; ScheduleCommand(() => Correct(false)); }
            return;
        }
        if (!input.Down) return;
        detector.OtherKey(); generation++; idle.Stop(); settled = null; deleting = null;
        for (var i = 0; i < 3; i++)
        {
            if (!hotkeys[i].Matches(input.Key, input.Control, input.Alt, input.Shift, input.Windows)) continue;
            pending = null;
            if (!input.Repeated) ScheduleCommand(i switch { 0 => () => Correct(false), 1 => Undo, _ => () => Correct(false, true) });
            return;
        }
        if (modifiers || !settings.Automatic || !hasPro() || !spelling.Ready) { pending = null; return; }
        if (Shortcut.QuickUndo(settings.QuickUndo, input.Key, input.Shift, modifiers, input.Repeated) && edit is { } last && last.Generation == generation - 1 &&
            Environment.TickCount64 <= backspaceUntil)
        {
            pending = last.Target; deleting = last; attempts = 14; idle.Interval = 35; idle.Start();
            return;
        }
        afterSpace = input.Key == 32;
        var letter = input.Key is >= 65 and <= 90 or 188 or 231;
        var continuing = input.Key is 8 or >= 48 and <= 57 or >= 96 and <= 111 or >= 186 and <= 192 or >= 219 and <= 222;
        if (!afterSpace && !letter && !continuing) { pending = null; return; }
        if (pending is null) hasBoundary = false;
        if (afterSpace || (letter && settings.CorrectWhileTyping && pending is null))
        {
            pending = TextFields.Capture();
            if (pending is null || !Permitted(pending, true)) { pending = null; return; }
            hasBoundary = afterSpace;
        }
        if (pending is null) return;
        typingLanguage = letter && settings.CorrectWhileTyping ? Native.Language(pending.Window) : null;
        attempts = 6; idle.Interval = afterSpace ? 75 : hasBoundary ? 120 : 100; idle.Start();
    }
    private void ScheduleCommand(Action action)
    {
        commandTarget = TextFields.Capture(); command = action; commandGeneration = generation; commandAttempts = 100;
        commandTimer.Start();
    }
    private void RunCommand()
    {
        var focused = TextFields.Capture();
        if (Paused || commandGeneration != generation || commandTarget is null || focused is null || !commandTarget.Same(focused) || --commandAttempts <= 0)
        { commandTimer.Stop(); command = null; return; }
        // Never insert text with the user's Ctrl/Alt/Shift still held. Do not
        // synthesize modifier releases; wait for the actual key-up instead.
        if (Native.ModifiersDown()) return;
        var action = command; command = null; commandTimer.Stop(); action?.Invoke();
    }
    private void Idle()
    {
        idle.Stop();
        if (Paused || !settings.Automatic || !hasPro() || pending is null) return;
        if (Native.ModifiersDown())
        {
            if (deleting is not null && --attempts > 0) idle.Start();
            else { pending = null; deleting = null; }
            return;
        }
        var current = TextFields.Read(pending);
        if (current is not null && current.Selection.Length != 0) { pending = null; return; }
        if (deleting is { } previous)
        {
            var caret = previous.OriginalSelection.Start + previous.Range.Length - previous.Before.Length;
            if (current is not null && previous.Generation == generation - 1 &&
                AutomaticCorrection.BackspaceRange(previous.Expected, previous.Range, caret, current.Value, current.Selection) is { } range)
            {
                pending = null; deleting = null;
                Restore(previous, current, range, new(range.Start + previous.Before.Length, 0));
                return;
            }
        }
        else if (current is not null && settled is not null && current.Value == settled.Value &&
            current.Selection == settled.Selection && current.Revision == settled.Revision &&
            (!afterSpace || AutomaticCorrection.SpaceDelivered(current.Value, current.Selection.Start)))
        {
            pending = null; settled = null;
            if (typingLanguage is null || typingLanguage == Native.Language(current.Target.Window))
                Correct(true, snapshot: current);
            return;
        }
        settled = current;
        if (--attempts <= 0) { pending = null; return; }
        idle.Interval = 25; idle.Start();
    }
    private bool Valid(string word, string language) =>
        (settings.ValidKnown(word) && Layout.Language(word) == language) || spelling.Valid(word, language);
    internal void Correct(bool automatic, bool character = false, FieldState? snapshot = null)
    {
        if (Paused || (automatic && !hasPro())) return;
        var target = snapshot?.Target ?? TextFields.Capture();
        var field = snapshot ?? (target is null ? null : TextFields.Read(target));
        if (field is null || target is null || !Permitted(target, automatic))
        { if (!automatic) Report("Поле недоступно: требуется поддержка UI Automation"); return; }
        if (!automatic && !character && edit is { } last && last.Target.Same(target) && field.Value == last.Expected)
        {
            var expected = last.OriginalSelection.Length > 0 ? last.Range : new TextSpan(last.OriginalSelection.Start + last.Range.Length - last.Before.Length, 0);
            if (field.Selection == expected || generation == last.Generation + 1) { Undo(); return; }
        }
        TextSpan range;
        string after;
        if (automatic)
        {
            var minimum = 0;
            if (protection is { } saved)
            {
                if (saved.Target.Same(target) && field.Value.StartsWith(saved.Prefix, StringComparison.Ordinal)) minimum = saved.End;
                else protection = null;
            }
            if (field.Selection.Length != 0) return;
            var plan = AutomaticCorrection.GetPlan(field.Value, field.Selection.Start, Valid,
                word => settings.IgnoredWords.Contains(word.ToLowerInvariant()), minimum,
                typingLanguage, !hasBoundary, settings.ProtectsPrefix);
            if (plan is null) return;
            range = plan.Range; after = plan.Text;
        }
        else
        {
            var candidate = field.Selection.Length > 0 ? field.Selection : character
                ? Layout.PreviousCharacter(field.Value, field.Selection.Start) : Layout.LastWord(field.Value, field.Selection.Start);
            if (candidate is not TextSpan chosen) { Report("Нет слова или символа для замены"); return; }
            range = chosen;
            after = Layout.Convert(field.Value.Substring(range.Start, range.Length), Native.Language(target.Window));
        }
        var before = field.Value.Substring(range.Start, range.Length);
        if (before == after) { if (!automatic) Report("В этих символах раскладки совпадают"); return; }
        var source = Layout.Language(before) ?? Native.Language(target.Window);
        var destination = Layout.Language(after) ?? (source == "ru" ? "en" : "ru");
        if (source is null || Native.FindLayout(destination) == 0)
        { Report("Добавьте русскую и английскую (США) раскладки Windows"); return; }
        if (!TextFields.Replace(field, range, after))
        { Report("Замена не подтверждена; повторная вставка не выполнялась"); return; }
        var expectedValue = Layout.Replace(field.Value, range, after);
        var changed = new TextSpan(range.Start, after.Length);
        var current = TextFields.Read(target);
        if (field.Selection.Length > 0 && current is not null && current.Value == expectedValue && current.Revision == field.Revision)
            TextFields.Select(current, changed);
        backspaceUntil = automatic ? Environment.TickCount64 + 2000 : 0;
        edit = new(target, before, expectedValue, changed, field.Selection, source, generation);
        if (!automatic)
        {
            protection = new(target, expectedValue[..changed.End], changed.End);
            if (before.Length >= 3 && before.All(char.IsLetter) && after.All(char.IsLetter) && !Valid(before, source) && !Valid(after, destination))
            { settings.KnownWords.Add(after.ToLowerInvariant()); TrySave(); }
        }
        Report(Native.SwitchLayout(target.Window, destination)
            ? $"Исправлено · отмена {hotkeys[0]}" : "Текст исправлен, но Windows не сменила раскладку");
    }
    private void TrySave() { try { settings.Save(); } catch (IOException) { Report("Не удалось сохранить настройки"); } catch (UnauthorizedAccessException) { Report("Нет доступа к файлу настроек"); } }
    private void Undo()
    {
        if (edit is not { } previous) { Report("Нет исправления для отмены"); return; }
        var field = TextFields.Read(previous.Target);
        if (field is null || field.Value != previous.Expected)
        { Report("Отмена недоступна: поле или текст изменились"); return; }
        Restore(previous, field, previous.Range, previous.OriginalSelection);
    }
    private void Restore(Edit previous, FieldState field, TextSpan range, TextSpan selection)
    {
        if (!TextFields.Replace(field, range, previous.Before)) { Report("Не удалось подтвердить отмену"); return; }
        var restored = Layout.Replace(field.Value, range, previous.Before);
        var end = previous.Range.Start + previous.Before.Length;
        protection = new(previous.Target, restored[..end], end);
        var current = TextFields.Read(previous.Target);
        if (current is not null && current.Value == restored && current.Revision == field.Revision)
            TextFields.Select(current, selection);
        edit = null;
        Report(Native.SwitchLayout(previous.Target.Window, previous.Source) ? "Исправление отменено" : "Текст восстановлен, но Windows не сменила раскладку");
    }
    public void Dispose() { idle.Dispose(); commandTimer.Dispose(); spelling.Dispose(); }
}
