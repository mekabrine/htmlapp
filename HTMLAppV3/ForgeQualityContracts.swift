import Foundation

/// Opening instruction for every Forge generation and edit prompt.
enum ForgeQualityMandate {
    static let preamble = """
    Make no mistakes. Before answering, verify every line you write: syntax, matching tags \
    and braces, every referenced ID and function exists, every handler is wired, every \
    storage key is read and written consistently, every native bridge call matches its \
    documented signature and is feature-detected, and every user flow works end to end on \
    the first run with no console errors. If something cannot be done honestly, implement \
    the closest truthful version and say so instead of faking it.
    """
}

/// What separates an HTMLApp that feels like an App Store app from a web page.
enum ForgeNativeAppFidelity {
    static let instructions = """
    REAL-APP FIDELITY (build it like a shipped native iOS app):
    - Behave exactly like a native app, not a website: no page reloads, no visible URLs, no \
    text selection or callouts on UI chrome (user-select:none, -webkit-touch-callout:none on \
    controls), no hover-only affordances, no rubber-banding of the whole page behind fixed \
    bars, instant (<100 ms) feedback on every tap, 44 pt minimum touch targets.
    - Navigation: real native tabs via the navigation manifest or HTMLAppNative.screens; \
    push/pop detail screens with a slide transition and an edge-swipe back gesture; large \
    title that collapses into a compact bar on scroll; bottom sheets with a grabber that can \
    be dragged down to dismiss; modal flows with Cancel/Done.
    - Use the native bridges wherever a real app would use a system component, always \
    feature-detected with HTMLAppNative.capabilities.has(name) and with a working web \
    fallback: ui.alert / ui.menu / ui.datePicker / ui.colorPicker / ui.list for system \
    dialogs, menus, pickers and long native lists; share.present for the share sheet; \
    haptics.play / haptics.pattern on selections, toggles, success and errors; \
    notifications.schedule for reminders; db.* (SQLite with search and vector search) or \
    appStorage for persistence; secureStorage for tokens and secrets; files.pick/read and \
    documents for import/export; photos, camera, contacts, calendar, reminders, location, \
    map, speech, vision, biometrics, clipboard, health, nfc, bluetooth, motion, music and \
    audio when the product calls for them; widgets.configure and liveActivities for \
    glanceable and ongoing state; spotlight and shortcuts so content is findable; \
    externalApps to hand off to Maps, Phone, Mail and Messages.
    - Lifecycle: persist state on every change (not only on unload); restore the exact \
    screen, scroll position, draft text and selection after the app is closed and reopened; \
    refresh time-sensitive data on visibilitychange/foreground; pause timers, media and \
    sensors when hidden and resume cleanly.
    - Data: optimistic updates with undo for destructive actions (swipe-to-delete with an \
    Undo toast), pull-to-refresh where data can refresh, empty states with a clear first \
    action, skeleton loading instead of spinners for content, offline-first with cached \
    last-known data and an honest "updated 5 min ago" label, input validation inline.
    - Polish: SF-style typography scale (-apple-system, Dynamic Type via rem), semantic \
    light/dark tokens, safe-area insets on every edge, spring-like transitions \
    (cubic-bezier(.2,.9,.25,1.1), 250–450 ms) on screens, sheets, list insertions and \
    removals, number changes and toggles; honor prefers-reduced-motion. Use Liquid Glass \
    (data-htmlapp-glass) on the floating chrome layer.
    - Accessibility: every control labelled, VoiceOver order matches visual order, focus \
    moves into opened sheets and back on close, contrast at WCAG AA in both themes.
    """
}
