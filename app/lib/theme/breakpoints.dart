/// Window widths at which layouts change.
library;

/// Window width at which the desktop-first shell replaces the mobile-first
/// one. Matches the start of Material's "expanded" window size class.
const double desktopBreakpoint = 840;

/// Window width under which a window is compact, as a phone held upright
/// is: Material's "compact" window size class.
const double compactBreakpoint = 600;
