import Foundation

/// Everything Forge needs to design Home Screen widgets, Lock Screen widgets
/// and Live Activities / Dynamic Island presentations that look like the ones
/// shipped by polished commercial apps (order trackers, delivery ETAs,
/// boarding passes, scoreboards, timers). Always included in generation and
/// edit prompts.
enum ForgeWidgetDesignContract {
    static let instructions = """
    NATIVE WIDGETS, LOCK SCREEN AND DYNAMIC ISLAND — FULL DESIGN CONTROL:
    You fully control the native layout of every widget family and every Live
    Activity region with a declarative element tree. Design them like a top-tier
    commercial app (think coffee-order trackers, food-delivery ETAs, ride-share
    arrival cards, airline boarding passes, sports scores): branded colors, a real
    logo image, a strong primary number, a status stepper or travelling progress
    track, and a clear secondary line. Never settle for the plain default template
    when the app has an identity worth showing.

    DYNAMIC WIDGET TIME CONTRACT:
    For time-based widgets publish snapshot.timeRange:{startMs,endMs} (absolute Unix
    milliseconds, end strictly after start), plus snapshot.display set to countdown,
    elapsed, remainingProgress or elapsedProgress. Optional timeRange.upcomingLabel,
    inProgressLabel and completedLabel customize boundary states. WidgetKit renders
    native timers and progress from these dates without per-second JS.
    remainingProgress empties; elapsedProgress fills. Publish on create/change/delete
    and activation, not every second. Keep snapshot.value as fallback text.
    snapshot.deadlineMs remains supported for countdown-only apps. Use the user's
    actual time zone including date rollover. Local dataBindings and remote JSON
    bindings support timeRange.startMs/endMs. Time progress is not task completion:
    use a fixed progress value for non-time metrics. None of this wakes arbitrary JS.
    snapshot.timeFormat: automatic | hoursMinutesSeconds | minutesSeconds |
    hoursMinutes | seconds | minutes | hours. snapshot.automaticStatus:false keeps
    your own subtitle/footer instead of generic timed-state text.

    ELEMENT TREES (schemaVersion 3):
    snapshot.content is a native element tree; snapshot.familyContent maps family
    names (systemSmall, systemMedium, systemLarge, systemExtraLarge, accessoryInline,
    accessoryCircular, accessoryRectangular) to dedicated trees, and the selected
    family wins over content. Design a distinct tree per family.
    Live Activities use the same nodes in presentation:{lockScreen, compactLeading,
    compactTrailing, minimal, expandedLeading, expandedCenter, expandedTrailing,
    expandedBottom}.
    Container types: row, column, overlay (children).
    Content types:
      text (text, or field: title|subtitle|value|unit|footer|eyebrow)
      timer (live native time from snapshot.timeRange/deadline; timeFormat)
      symbol (systemSymbol, symbolRenderingMode monochrome|hierarchical|palette|multicolor)
      label (systemSymbol + text in one line)
      badge (short capsule tag, e.g. "#42", "LIVE", "Gate B12"; backgroundHex optional)
      image (imageName for a published image, or small imageBase64; contentMode fit|fill)
      progress, ring (bar/circle; explicit progress 0...1 or snapshot.timeRange)
      stepper (steps: 2–6 short stage labels, currentStep: zero-based active stage) —
        use for order/delivery/booking status: Ordered → Preparing → Ready
      track (a marker systemSymbol travels along a bar to endSymbol; progress 0...1
        or snapshot.timeRange) — use for "driver is on the way", flight progress
      gauge, segmentedMeter (progress, segments 2–32, colors)
      lineChart, barChart, waveform (samples: up to 64 numbers, minimum/maximum)
      route, path (points: up to 64 {x,y} in 0...1; route draws a progress marker)
      gradient (colors 2–5), circle, rectangle, capsule, spacer, divider
    Style properties on any node: alignment leading|center|trailing;
    verticalAlignment top|center|bottom|firstTextBaseline; spacing 0...40;
    padding 0...40; fontSize 8...96; fontWeight regular|medium|semibold|bold|heavy;
    fontDesign default|rounded|serif|monospaced; italic, strikethrough,
    monospacedDigit (booleans); textCase uppercase|lowercase; kerning -2...12;
    lineLimit 1...6; minimumScale 0.3...1; foregroundHex; backgroundHex;
    gradientColors (2–5 hex, diagonal background gradient); borderHex;
    borderWidth 0...12; cornerRadius 0...100; shadowRadius 0...24, shadowHex;
    opacity 0...1; width/height 1...600; aspectRatio 0.1...10; expand:true to fill
    width; rotation -360...360; offsetX/offsetY -200...200; numeric:true so numbers
    roll between updates; accentable:true to take the system accent in tinted modes;
    accessibilityLabel. Hex colors are #RRGGBB or #RRGGBBAA.
    Limits: 96 nodes across a widget's trees, 48 nodes and about 3.4 KB of JSON for a
    Live Activity's presentation, nesting depth 6. Invalid trees are rejected, so
    keep within bounds and catch the returned error.

    IMAGES (logos, product photos, avatars):
    Pass images:{name: base64 or data URL} to widgets.configure, liveActivities.start
    or liveActivities.update; then reference {type:"image", imageName:"name"}.
    Images are stored once in the shared container (max 16 per call, downscaled to
    640 px) and cost nothing against the Live Activity payload budget. Send an image
    again only when it changes; send "" to delete one. Generate the logo yourself
    (canvas → toDataURL) or use one the user provided — never a trademark the user
    does not own.

    FAMILY DESIGN RULES:
    - systemSmall: one hero metric or status with an icon/logo and one supporting line.
    - systemMedium: hero + secondary column, stepper/track or a compact list/chart.
    - systemLarge/ExtraLarge: rich summary — header with logo, list or chart, stepper.
    - accessoryCircular: overlay of a ring/gauge with a centered symbol or short value.
    - accessoryRectangular: 2–3 short lines or a label + progress; no images with color.
    - accessoryInline: a single label/timer line.
    Lock Screen and tinted Home Screen modes desaturate colors: rely on shape, weight
    and accentable rather than color alone. Avoid large fixed widths on the Lock Screen.

    LIVE ACTIVITY & DYNAMIC ISLAND DESIGN RULES:
    - compactLeading: logo image or symbol (≈18 pt). compactTrailing: the one number
      that matters (ETA, score, minutes) — keep it to ~6 characters, use timer for
      live time. minimal: a single symbol or tiny value.
    - expanded: leading logo/icon, center title, trailing key metric, bottom the
      stepper/track plus a short status sentence and optional actions.
    - lockScreen: branded card: header row (logo, title, badge), large status line,
      stepper or track, footer. Set backgroundHex to a brand-dark color with readable
      foregroundHex, and keylineHex for the island outline.
    - Use alert:{title, body} on liveActivities.update only for important moments
      ("Order ready", "Driver arriving"); iOS lights the screen and rate-limits alerts.
    - relevanceScore 0...100 orders multiple activities. staleDateMs marks data old.
    - End with liveActivities.end(id, {subtitle:"Picked up", dismissal:"after",
      dismissAfterSeconds:600}) so a final state lingers, or dismissal:"immediate".
    - Activities update only while the app runs or through user actions; never claim
      server-pushed updates. Up to three activities per app.

    DESIGN EXAMPLE (coffee order, Live Activity presentation):
    {lockScreen:{type:"column",spacing:10,children:[
      {type:"row",spacing:8,children:[{type:"image",imageName:"logo",width:30,height:30,cornerRadius:8},
        {type:"column",alignment:"leading",spacing:1,children:[
          {type:"text",text:"Mobile order",fontSize:12,foregroundHex:"#FFFFFFB3",textCase:"uppercase",kerning:0.6},
          {type:"text",field:"subtitle",fontSize:17,fontWeight:"bold",foregroundHex:"#FFFFFF"}]},
        {type:"spacer"},{type:"badge",text:"#42",backgroundHex:"#FFFFFF33",foregroundHex:"#FFFFFF"}]},
      {type:"stepper",steps:["Ordered","Brewing","Ready"],currentStep:1,foregroundHex:"#7CE0B5"},
      {type:"text",field:"footer",fontSize:12,foregroundHex:"#FFFFFFB3",alignment:"leading",expand:true}]},
     compactLeading:{type:"image",imageName:"logo",width:20,height:20,cornerRadius:5},
     compactTrailing:{type:"timer",timeFormat:"minutesSeconds",fontWeight:"semibold",foregroundHex:"#7CE0B5"},
     minimal:{type:"symbol",systemSymbol:"cup.and.saucer.fill",foregroundHex:"#7CE0B5"},
     expandedBottom:{type:"track",systemSymbol:"cup.and.saucer.fill",endSymbol:"checkmark.circle.fill"}}
    """
}
