// With both UseWPF and UseWindowsForms enabled, several type names exist in both
// System.Windows.* and System.Windows.Forms.*. Default the ambiguous ones to the WPF types;
// WinForms types are referenced via the `WinForms` alias where needed (see TrayController).
global using Application = System.Windows.Application;
global using Clipboard = System.Windows.Clipboard;
global using MessageBox = System.Windows.MessageBox;
global using Button = System.Windows.Controls.Button;
global using CheckBox = System.Windows.Controls.CheckBox;
global using ComboBox = System.Windows.Controls.ComboBox;
global using Control = System.Windows.Controls.Control;
global using HorizontalAlignment = System.Windows.HorizontalAlignment;
global using KeyEventArgs = System.Windows.Input.KeyEventArgs;
global using ListBox = System.Windows.Controls.ListBox;
global using Orientation = System.Windows.Controls.Orientation;
global using RadioButton = System.Windows.Controls.RadioButton;
global using RichTextBox = System.Windows.Controls.RichTextBox;
global using TextBox = System.Windows.Controls.TextBox;
global using UserControl = System.Windows.Controls.UserControl;
