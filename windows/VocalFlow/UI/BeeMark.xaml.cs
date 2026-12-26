using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;

namespace VocalFlow.UI;

/// <summary>
/// AgentPanda's mascot, an original bee drawn as vectors so it stays sharp at any size. Port of the macOS
/// BeeMark: with <see cref="Animated"/> the wings flutter (7 Hz) and the bee gently hovers, unless
/// Windows animations are turned off.
/// </summary>
public partial class BeeMark : UserControl
{
    public static readonly DependencyProperty AnimatedProperty = DependencyProperty.Register(
        nameof(Animated), typeof(bool), typeof(BeeMark), new PropertyMetadata(false, (d, _) => ((BeeMark)d).UpdateAnimation()));

    public bool Animated
    {
        get => (bool)GetValue(AnimatedProperty);
        set => SetValue(AnimatedProperty, value);
    }

    public BeeMark()
    {
        InitializeComponent();
        Loaded += (_, _) => UpdateAnimation();
        Unloaded += (_, _) => Stop();
    }

    private void UpdateAnimation()
    {
        if (!IsLoaded) return;
        if (!Animated || !SystemParameters.ClientAreaAnimation)
        {
            Stop();
            return;
        }
        var flap = TimeSpan.FromSeconds(1.0 / 14); // half of one 7 Hz wingbeat
        BackWing.BeginAnimation(RotateTransform.AngleProperty, Swing(14, -14, flap));
        FrontWing.BeginAnimation(RotateTransform.AngleProperty, Swing(-16, 16, flap));
        HoverShift.BeginAnimation(TranslateTransform.YProperty, Swing(-3, 3, TimeSpan.FromSeconds(0.71)));
    }

    private static DoubleAnimation Swing(double from, double to, TimeSpan half) => new(from, to, half)
    {
        AutoReverse = true,
        RepeatBehavior = RepeatBehavior.Forever,
        EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut },
    };

    private void Stop()
    {
        BackWing.BeginAnimation(RotateTransform.AngleProperty, null);
        FrontWing.BeginAnimation(RotateTransform.AngleProperty, null);
        HoverShift.BeginAnimation(TranslateTransform.YProperty, null);
    }
}
