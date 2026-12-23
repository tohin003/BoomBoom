using Microsoft.UI.Xaml.Markup;

namespace BoomBoom.UI.Design;

/// The few styles and brushes of BoomBoom's own, as text: only markup can follow the theme by itself.
public static class Styles
{
    private const string Head =
        """<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">""";

    // Everything that WinUI draws on its accent colour in the light theme. There it is white, for a dark blue; on yellow
    // only black can be read. Each key is named because WinUI's own aliases are bound to its white before BoomBoom starts.
    private static readonly string[] OnAccent =
    [
        "TextOnAccentFillColorPrimaryBrush", "TextOnAccentFillColorDefaultBrush", "TextOnAccentAAFillColorPrimaryBrush",
        "AccentButtonForeground", "AccentButtonForegroundPointerOver",
        "ToggleButtonForegroundChecked", "ToggleButtonForegroundCheckedPointerOver",
        "SplitButtonForegroundChecked", "SplitButtonForegroundCheckedPointerOver",
        "AppBarToggleButtonForegroundChecked", "AppBarToggleButtonForegroundCheckedPointerOver",
        "AppBarToggleButtonCheckGlyphForegroundChecked", "AppBarToggleButtonCheckGlyphForegroundCheckedPointerOver",
        "CommandBarFlyoutAppBarButtonForegroundChecked", "CommandBarFlyoutAppBarButtonForegroundCheckedPointerOver",
        "RadioButtonCheckGlyphFill", "RadioButtonCheckGlyphFillPointerOver", "RadioButtonCheckGlyphFillPressed",
        "CheckBoxCheckGlyphForegroundChecked", "CheckBoxCheckGlyphForegroundCheckedPointerOver",
        "CheckBoxCheckGlyphForegroundIndeterminate", "CheckBoxCheckGlyphForegroundIndeterminatePointerOver",
        "ToggleSwitchKnobFillOn", "ToggleSwitchKnobFillOnPointerOver", "ToggleSwitchKnobFillOnPressed",
        "ListViewItemCheckBrush", "GridViewItemCheckBrush", "ListViewItemDragForeground", "GridViewItemDragForeground",
        "InfoBadgeForeground", "PersonPictureEllipseBadgeForegroundThemeBrush",
    ];

    private static readonly string[] OnAccentPressed =
    [
        "TextOnAccentFillColorSecondaryBrush", "TextOnAccentAAFillColorSecondaryBrush", "AccentButtonForegroundPressed",
        "ToggleButtonForegroundCheckedPressed", "SplitButtonForegroundCheckedPressed",
        "AppBarToggleButtonForegroundCheckedPressed", "AppBarToggleButtonCheckGlyphForegroundCheckedPressed",
        "CommandBarFlyoutAppBarButtonForegroundCheckedPressed",
        "CheckBoxCheckGlyphForegroundCheckedPressed", "CheckBoxCheckGlyphForegroundIndeterminatePressed",
        "ListViewItemCheckPressedBrush", "GridViewItemCheckPressedBrush",
    ];

    private static string Brush(string key, string colour) => $"""<SolidColorBrush x:Key="{key}" Color="{colour}"/>""";

    private static string Colours => $"""
        {Head}<ResourceDictionary.ThemeDictionaries>
          <ResourceDictionary x:Key="Light">
            {string.Concat(OnAccent.Select(it => Brush(it, "#FF000000")))}
            {string.Concat(OnAccentPressed.Select(it => Brush(it, "#B3000000")))}
            {Brush("BoomAccentText", "#FF7A5C00")}
          </ResourceDictionary>
          <ResourceDictionary x:Key="Default">{Brush("BoomAccentText", "#FFFFD60A")}</ResourceDictionary>
          <ResourceDictionary x:Key="HighContrast">{Brush("BoomAccentText", "{ThemeResource SystemColorHighlightColor}")}</ResourceDictionary>
        </ResourceDictionary.ThemeDictionaries></ResourceDictionary>
        """;

    private const string Shapes = Head + """
          <Style x:Key="BoomRowTitle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="14"/>
            <Setter Property="LineHeight" Value="20"/>
            <Setter Property="Foreground" Value="{ThemeResource TextFillColorPrimaryBrush}"/>
          </Style>
          <Style x:Key="BoomRowTitlePlaying" TargetType="TextBlock">
            <Setter Property="FontSize" Value="14"/>
            <Setter Property="LineHeight" Value="20"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Foreground" Value="{ThemeResource BoomAccentText}"/>
          </Style>
          <Style x:Key="BoomSecondary" TargetType="TextBlock">
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="LineHeight" Value="16"/>
            <Setter Property="Foreground" Value="{ThemeResource TextFillColorSecondaryBrush}"/>
          </Style>
          <!-- A button that is only its content until the pointer comes: rows, cards and plain icons. -->
          <Style x:Key="BoomPlainButton" TargetType="Button">
            <Setter Property="Background" Value="{ThemeResource SubtleFillColorTransparentBrush}"/>
            <Setter Property="Foreground" Value="{ThemeResource TextFillColorPrimaryBrush}"/>
            <Setter Property="Padding" Value="0"/>
            <Setter Property="MinWidth" Value="0"/>
            <Setter Property="MinHeight" Value="0"/>
            <Setter Property="CornerRadius" Value="6"/>
            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
            <Setter Property="VerticalContentAlignment" Value="Stretch"/>
            <Setter Property="UseSystemFocusVisuals" Value="True"/>
            <Setter Property="Template">
              <Setter.Value>
                <ControlTemplate TargetType="Button">
                  <Grid x:Name="Ground" Background="{TemplateBinding Background}" CornerRadius="{TemplateBinding CornerRadius}">
                    <VisualStateManager.VisualStateGroups>
                      <VisualStateGroup x:Name="CommonStates">
                        <VisualState x:Name="Normal"/>
                        <VisualState x:Name="PointerOver">
                          <VisualState.Setters><Setter Target="Ground.Background" Value="{ThemeResource SubtleFillColorSecondaryBrush}"/></VisualState.Setters>
                        </VisualState>
                        <VisualState x:Name="Pressed">
                          <VisualState.Setters><Setter Target="Ground.Background" Value="{ThemeResource SubtleFillColorTertiaryBrush}"/></VisualState.Setters>
                        </VisualState>
                        <VisualState x:Name="Disabled">
                          <VisualState.Setters><Setter Target="Inside.Foreground" Value="{ThemeResource TextFillColorDisabledBrush}"/></VisualState.Setters>
                        </VisualState>
                      </VisualStateGroup>
                    </VisualStateManager.VisualStateGroups>
                    <ContentPresenter x:Name="Inside" Content="{TemplateBinding Content}" Foreground="{TemplateBinding Foreground}"
                      Padding="{TemplateBinding Padding}" HorizontalContentAlignment="{TemplateBinding HorizontalContentAlignment}"
                      VerticalContentAlignment="{TemplateBinding VerticalContentAlignment}" AutomationProperties.AccessibilityView="Raw"/>
                  </Grid>
                </ControlTemplate>
              </Setter.Value>
            </Setter>
          </Style>
        </ResourceDictionary>
        """;

    private static bool isAdded;

    /// Before the first window. Last in the list, because the last one is asked first.
    public static void Add()
    {
        if (isAdded) return;
        isAdded = true;
        var merged = Application.Current.Resources.MergedDictionaries;
        // Two readings: the styles look the colours up while they are read.
        merged.Add((ResourceDictionary)XamlReader.Load(Colours));
        merged.Add((ResourceDictionary)XamlReader.Load(Shapes));
    }
}
