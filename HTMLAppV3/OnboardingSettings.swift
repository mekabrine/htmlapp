import SwiftUI

// MARK: - Onboarding: a short course in using HTMLApp

/// A paged, animated tutorial that teaches what HTMLApp can do and how to do
/// it: create with Forge, edit, use native features, organize, share, then a
/// hands-on practice run and optional permissions.
struct OnboardingView: View {
    @Binding var complete: Bool
    @AppStorage("libraryLayout") private var libraryLayout = "list"
    @AppStorage("htmlapp.dictationEngine") private var dictationEngine = "apple"
    @State private var page = 0
    @State private var forward = true
    @State private var showAISetup = false
    @State private var showForgePractice = false
    @State private var showMenuExample = false
    @StateObject private var dictationTest = ForgeDictation()
    @State private var dictationTestPressed = false

    private let pages = OnboardingPage.allCases

    var body: some View {
        VStack(spacing: 0) {
            header
            if pages[page] == .permissions {
                VStack {
                    HTMLAppFirstRunPermissionsView(onFinished: { complete = true })
                    Button("Not Now") { complete = true }
                        .padding(.vertical, 12)
                }
                .transition(pageTransition)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 14) {
                            HTMLIconTitleHeader(symbol: pages[page].symbol, tint: pages[page].tint,
                                                eyebrow: pages[page].eyebrow, title: pages[page].title)
                                .padding(.top, 24)
                            Text(pages[page].detail)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .htmlAppear(delay: 0.05)
                        VStack(alignment: .leading, spacing: 22) {
                            lesson(for: pages[page])
                        }
                        .padding(.top, 6)
                        .htmlAppear(delay: 0.12)
                    }
                    .frame(maxWidth: 600)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
                }
                .id(page)
                .transition(pageTransition)
                .safeAreaInset(edge: .bottom) { footer }
            }
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .animation(HTMLAppMotion.preferred, value: page)
        .sheet(isPresented: $showForgePractice) {
            AIGenerationView(demoMode: true)
                .interactiveDismissDisabled(false)
        }
        .sheet(isPresented: $showAISetup) {
            CompatNavigationStack {
                AIConfigurationSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showAISetup = false }
                        }
                    }
            }
        }
    }

    private var pageTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private var header: some View {
        HStack {
            Button {
                go(to: page - 1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .htmlGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .opacity(page > 0 ? 1 : 0)
            .disabled(page == 0)
            .accessibilityLabel("Back")
            Spacer()
            HStack(spacing: 6) {
                ForEach(pages.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? Color.primary : Color.secondary.opacity(0.25))
                        .frame(width: index == page ? 22 : 7, height: 7)
                }
            }
            .animation(HTMLAppMotion.bouncy, value: page)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Lesson \(page + 1) of \(pages.count)")
            Spacer()
            Button("Skip") { complete = true }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .htmlGlassCapsule(interactive: true)
                .buttonStyle(.plain)
                .opacity(pages[page] == .permissions ? 0 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    private var footer: some View {
        Button {
            go(to: page + 1)
        } label: {
            HStack {
                Text(page == 0 ? "Show Me How" : pages[page] == .practice ? "Finish" : "Next")
                Image(systemName: "arrow.right")
            }
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .htmlGlassButtonStyle(prominent: true)
        .controlSize(.large)
        .frame(maxWidth: 600)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func go(to target: Int) {
        guard target >= 0 else { return }
        guard target < pages.count else { complete = true; return }
        forward = target > page
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(HTMLAppMotion.preferred) { page = target }
    }

    // MARK: Lessons

    @ViewBuilder
    private func lesson(for page: OnboardingPage) -> some View {
        switch page {
        case .welcome:
            OnboardingStep(number: 1, title: "Describe an idea", text: "Type it or hold the microphone and say it — \u{201C}a habit tracker with streaks and a Lock Screen widget.\u{201D}", symbol: "text.bubble.fill", tint: .indigo)
            OnboardingStep(number: 2, title: "Forge builds a real app", text: "It plans, researches, designs, writes and tests a complete app with saved data, native tabs and widgets.", symbol: "hammer.fill", tint: .purple)
            OnboardingStep(number: 3, title: "Use it like any app", text: "It lives in your Library, works offline, and can go on your Home Screen.", symbol: "iphone.gen3", tint: .blue)
        case .forge:
            ForgePipelineDemo()
            OnboardingTip(symbol: "forward.fill", text: "On slow internet, tap **Skip** next to an optional step — web research, the design pass or icon generation — and Forge keeps going without it.")
            OnboardingTip(symbol: "wand.and.stars", text: "Forge picks the visual style for you. Want something specific? Just say it in your idea: \u{201C}dark, neon, playful.\u{201D}")
            OnboardingTip(symbol: "bubble.left.and.bubble.right.fill", text: "Forge is one assistant: ask it to **build** an app, **change** one you have, or just **ask a question** like \u{201C}which of my apps tracks spending?\u{201D} It asks before reading any app's code or data.")
        case .editing:
            OnboardingStep(number: 1, title: "Talk to change it", text: "While an app is open in Forge, drag the floating microphone onto the screen and say what to change. It applies and saves automatically.", symbol: "mic.fill", tint: .orange)
            OnboardingStep(number: 2, title: "Or type a careful edit", text: "Long-press an app › Edit with AI to review the change in a preview before saving.", symbol: "square.and.pencil", tint: .pink)
            OnboardingStep(number: 3, title: "Undo anything", text: "Every AI edit keeps the previous version. Restore it any time from the app's history.", symbol: "arrow.uturn.backward.circle.fill", tint: .teal)
        case .native:
            WebsiteComparisonCard()
            DynamicIslandDemo()
            OnboardingStep(number: 1, title: "Nothing to host or keep online", text: "No server, domain, sign-up or monthly bill. Each app is saved on your device and opens instantly, even in airplane mode.", symbol: "wifi.slash", tint: .green)
            OnboardingStep(number: 2, title: "Things a browser can't do", text: "Home and Lock Screen widgets, Live Activities in the Dynamic Island, notification buttons, custom keyboards, Health, NFC, Bluetooth and background updates.", symbol: "rectangle.3.group.fill", tint: .blue)
            OnboardingStep(number: 3, title: "Feels like a real app", text: "Full screen with no browser bars, native tabs and sheets, Liquid Glass, haptics, Face ID and its own Home Screen icon.", symbol: "iphone", tint: .indigo)
            OnboardingStep(number: 4, title: "Private by default", text: "Your data stays on your device. Apps can't track you across sites, and each one asks before using the camera, location or another app's data.", symbol: "lock.shield.fill", tint: .teal)
            OnboardingStep(number: 5, title: "Apps that work together", text: "With your permission, a budget app can read your shopping list app, or a widget can show data from several apps.", symbol: "link", tint: .orange)
            OnboardingStep(number: 6, title: "Grows with you", text: "Change any app by talking to Forge, keep every version, and send updates to friends nearby without sharing a link.", symbol: "arrow.triangle.2.circlepath", tint: .purple)
        case .library:
            VStack(alignment: .leading, spacing: 14) {
                Text("Choose your Library layout").font(.headline)
                Picker("Library layout", selection: $libraryLayout) {
                    Label("List", systemImage: "list.bullet").tag("list")
                    Label("Grid", systemImage: "square.grid.2x2").tag("grid")
                }
                .pickerStyle(.segmented)
                Text(libraryLayout == "grid"
                     ? "Icons on pages, like your Home Screen."
                     : "Names and details, easy to scan.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(18)
            .htmlGlassCard()
            longPressExample
            OnboardingTip(symbol: "folder.fill", text: "Make folders from **More**, search everything from the search bar, and add any app to your Home Screen.")
        case .sharing:
            OnboardingStep(number: 1, title: "Send to a nearby iPhone", text: "Share › Nearby Devices. If your friend already has the app, HTMLApp offers to update it instead of making a copy.", symbol: "dot.radiowaves.left.and.right", tint: .cyan)
            OnboardingStep(number: 2, title: "Export the code", text: "Share › Export Raw Code gives you a single HTML file. You can leave out the icon to keep it small.", symbol: "chevron.left.forwardslash.chevron.right", tint: .gray)
            OnboardingStep(number: 3, title: "Back up and sync", text: "Settings › Sync & Backup keeps full backups and optional iCloud sync.", symbol: "icloud.fill", tint: .blue)
        case .practice:
            VStack(alignment: .leading, spacing: 12) {
                Text("Try Forge with a working calculator — no AI account needed.")
                    .font(.headline)
                Button { showForgePractice = true } label: {
                    Label("Start Hands-On Practice", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .htmlGlassButtonStyle(prominent: true)
                Button { showAISetup = true } label: {
                    Label("Connect an AI Provider", systemImage: "key.horizontal.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .htmlGlassButtonStyle()
                Text("Real Forge uses your own AI provider. You can connect it now or later in Settings › Create.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(18)
            .htmlGlassCard()
            dictationPractice
        case .permissions:
            EmptyView()
        }
    }

    private var longPressExample: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Try a long press").font(.headline)
            HStack(spacing: 14) {
                Image(systemName: "app.fill")
                    .font(.system(size: 33))
                    .foregroundStyle(.white)
                    .frame(width: 60, height: 60)
                    .background(Color.indigo, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Example App").font(.headline)
                    Text("Press and hold").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .htmlGlassCard(cornerRadius: 18, interactive: true)
            .scaleEffect(showMenuExample ? 0.98 : 1)
            .onLongPressGesture {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(HTMLAppMotion.bouncy) { showMenuExample.toggle() }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Press and hold to reveal example app actions.")
            if showMenuExample {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Edit with AI · Edit Raw Code", systemImage: "sparkles")
                    Label("Favorite · Move To · Permissions", systemImage: "star.fill")
                    Label("Share · Add to Home Screen", systemImage: "square.and.arrow.up")
                    Label("Delete (asks first)", systemImage: "trash")
                }
                .font(.subheadline)
                .padding(16)
                .htmlGlassCard(cornerRadius: 16)
                .transition(.htmlRise)
            } else {
                Button("Show Example Menu") {
                    withAnimation(HTMLAppMotion.bouncy) { showMenuExample = true }
                }
                .font(.subheadline.weight(.medium))
            }
        }
    }

    private var dictationPractice: some View {
        VStack(spacing: 14) {
            Text("Test your microphone").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: dictationTest.recording ? "waveform" : "mic.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(dictationTest.recording ? Color.white : Color.accentColor)
                .frame(width: 92, height: 92)
                .background(Circle().fill(dictationTest.recording ? Color.red : Color.accentColor.opacity(0.14)))
                .scaleEffect(dictationTest.recording ? 1.08 : 1)
                .animation(HTMLAppMotion.bouncy, value: dictationTest.recording)
                .accessibilityLabel("Hold to dictate, release to transcribe")
                .onLongPressGesture(minimumDuration: 0.1, pressing: { pressing in
                    if pressing && !dictationTestPressed {
                        dictationTestPressed = true
                        Task { await dictationTest.start() }
                    } else if !pressing && dictationTestPressed {
                        dictationTestPressed = false
                        dictationTest.release()
                    }
                }, perform: {})
            Text(dictationTest.transcript.isEmpty ? "Hold, speak, release — your words appear here." : dictationTest.transcript)
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Picker("Dictation engine", selection: $dictationEngine) {
                Text("Apple Live").tag("apple")
                Text("Record & Transcribe").tag("whisper")
            }
            .pickerStyle(.segmented)
            Text(dictationTest.status).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(18)
        .htmlGlassCard()
    }

    // MARK: Demo app used by Forge practice mode

    static let calculatorDemoHTML = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>body{font:20px -apple-system;margin:0;padding:16px;background:#f4f4f7;color:#17171a}
    #screen{text-align:right;font-size:30px;background:white;border-radius:10px;padding:12px;margin-bottom:10px}
    main{display:grid;grid-template-columns:repeat(4,1fr);gap:8px}
    button{padding:16px 2px;border:0;border-radius:12px;background:white;font:inherit}
    button:last-child{background:#3378ed;color:white}</style></head><body>
    <div id="screen">0</div><main>
    <button>7</button><button>8</button><button>9</button><button>÷</button>
    <button>4</button><button>5</button><button>6</button><button>×</button>
    <button>1</button><button>2</button><button>3</button><button>−</button>
    <button>C</button><button>0</button><button>+</button><button>=</button>
    </main><script>
    let a=null,op=null,input="0";
    const screen=document.querySelector("#screen");
    document.querySelector("main").addEventListener("click",e=>{
      if(e.target.tagName!=="BUTTON")return;
      const t=e.target.textContent;
      if(/^\\d$/.test(t)){input=input==="0"?t:input+t;}
      else if(t==="C"){a=null;op=null;input="0";}
      else if(t==="="&&op&&a!==null){
        const b=Number(input);
        const result=op==="+"?a+b:op==="−"?a-b:op==="×"?a*b:b===0?"Error":a/b;
        input=String(result);a=null;op=null;
      }else if(["+","−","×","÷"].includes(t)){a=Number(input);op=t;input="0";}
      screen.textContent=input;
    });
    </script></body></html>
    """
}

private enum OnboardingPage: Int, CaseIterable {
    case welcome, forge, editing, native, library, sharing, practice, permissions

    var eyebrow: String {
        switch self {
        case .welcome: return "Welcome to HTMLApp"
        case .forge: return "How Forge works"
        case .editing: return "Changing an app"
        case .native: return "More than a web page"
        case .library: return "Your Library"
        case .sharing: return "Sharing"
        case .practice: return "Practice"
        case .permissions: return "Permissions"
        }
    }

    var title: String {
        switch self {
        case .welcome: return "Describe it. Get a real app."
        case .forge: return "Watch it build, step by step"
        case .editing: return "Edit by talking"
        case .native: return "Why not just make a website?"
        case .library: return "Everything in one place"
        case .sharing: return "Share, update, export"
        case .practice: return "Try it yourself"
        case .permissions: return "Optional permissions"
        }
    }

    var detail: String {
        switch self {
        case .welcome: return "HTMLApp turns ideas into apps that run on your iPhone and iPad — no coding needed."
        case .forge: return "Forge plans your idea, looks up what it needs, designs it and tests it before you see it."
        case .editing: return "Say what to change and Forge updates the app and saves it."
        case .native: return "A website lives in a browser tab and needs hosting to stay online. An HTMLApp is a real app on your iPhone and iPad."
        case .library: return "Folders, favorites, search and quick actions for every app."
        case .sharing: return "Send apps to friends nearby, export code, or back everything up."
        case .practice: return "A safe sandbox that never touches your Library."
        case .permissions: return ""
        }
    }

    var symbol: String {
        switch self {
        case .welcome: return "sparkles"
        case .forge: return "hammer.fill"
        case .editing: return "mic.fill"
        case .native: return "rectangle.3.group.fill"
        case .library: return "square.grid.2x2.fill"
        case .sharing: return "dot.radiowaves.left.and.right"
        case .practice: return "play.fill"
        case .permissions: return "hand.raised.fill"
        }
    }

    var tint: Color {
        switch self {
        case .welcome: return .indigo
        case .forge: return .purple
        case .editing: return .orange
        case .native: return .green
        case .library: return .blue
        case .sharing: return .cyan
        case .practice: return .pink
        case .permissions: return .indigo
        }
    }
}

/// Honest side-by-side: "Limited" where websites can partly do something
/// (offline caching, web push) rather than claiming they can't.
private struct WebsiteComparisonCard: View {
    private enum Support { case yes, limited, no }
    private let rows: [(String, Support)] = [
        ("Works fully offline", .limited),
        ("No hosting, domain or server", .no),
        ("Home & Lock Screen widgets", .no),
        ("Live Activities & Dynamic Island", .no),
        ("Notifications with buttons", .limited),
        ("Health, NFC, Bluetooth, keyboards", .no),
        ("Data stays on your device", .limited),
        ("Change it by talking", .no)
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("").frame(maxWidth: .infinity, alignment: .leading)
                Text("Website").frame(width: 70)
                Text("HTMLApp").frame(width: 70)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.bottom, 8)
            ForEach(rows.indices, id: \.self) { index in
                HStack {
                    Text(rows[index].0)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    mark(rows[index].1).frame(width: 70)
                    mark(.yes).frame(width: 70)
                }
                .padding(.vertical, 7)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(rows[index].0): website \(label(rows[index].1)), HTMLApp yes")
                if index < rows.count - 1 { Divider() }
            }
        }
        .padding(16)
        .htmlGlassCard(cornerRadius: 18)
    }

    @ViewBuilder private func mark(_ support: Support) -> some View {
        switch support {
        case .yes:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .limited:
            Text("Limited").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
        case .no:
            Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    private func label(_ support: Support) -> String {
        switch support {
        case .yes: return "yes"
        case .limited: return "limited"
        case .no: return "no"
        }
    }
}

private struct OnboardingStep: View {
    let number: Int
    let title: String
    let text: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 34, alignment: .center)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number). \(title). \(text)")
    }
}

private struct OnboardingTip: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// An animated checklist of Forge's real build stages.
private struct ForgePipelineDemo: View {
    private let stages: [(String, String, Bool)] = [
        ("Understanding your idea", "text.magnifyingglass", false),
        ("Researching the web", "globe", true),
        ("Building the app", "hammer.fill", false),
        ("Polishing the design", "paintbrush.fill", true),
        ("Testing every button", "checkmark.seal.fill", false),
        ("Designing the icon", "app.badge.fill", true)
    ]
    @State private var active = 0
    @State private var timer: Timer?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(stages.indices, id: \.self) { index in
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(index == active ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08))
                            .frame(width: 30, height: 30)
                        Image(systemName: index < active ? "checkmark" : stages[index].1)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(index == active ? Color.accentColor : Color.secondary)
                    }
                    Text(stages[index].0)
                        .font(.subheadline.weight(index == active ? .semibold : .regular))
                        .foregroundStyle(index > active ? .secondary : .primary)
                    Spacer()
                    if stages[index].2 && index == active {
                        Text("Skip")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .htmlGlassCapsule()
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            }
        }
        .padding(16)
        .htmlGlassCard()
        .animation(HTMLAppMotion.bouncy, value: active)
        .onAppear {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.1, repeats: true) { _ in
                Task { @MainActor in active = (active + 1) % (stages.count + 1) }
            }
        }
        .onDisappear { timer?.invalidate(); timer = nil }
        .accessibilityElement(children: .combine)
    }
}

/// A miniature Dynamic Island that expands like a live order tracker.
private struct DynamicIslandDemo: View {
    @State private var expanded = false
    @State private var step = 0
    @State private var timer: Timer?

    var body: some View {
        VStack {
            ZStack {
                RoundedRectangle(cornerRadius: expanded ? 34 : 22, style: .continuous)
                    .fill(Color.black)
                    .frame(width: expanded ? 300 : 150, height: expanded ? 118 : 40)
                if expanded {
                    VStack(spacing: 10) {
                        HStack {
                            Image(systemName: "cup.and.saucer.fill").foregroundStyle(.green)
                            Text(["Order received", "Brewing your latte", "Ready for pickup"][step])
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            Spacer()
                            Text(["8 min", "4 min", "Ready"][step])
                                .font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.green)
                        }
                        HStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { index in
                                Circle().fill(index <= step ? Color.green : Color.white.opacity(0.25)).frame(width: 9, height: 9)
                                if index < 2 {
                                    Capsule().fill(index < step ? Color.green : Color.white.opacity(0.25)).frame(height: 3)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .frame(width: 300)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                } else {
                    HStack {
                        Image(systemName: "cup.and.saucer.fill").foregroundStyle(.green).font(.caption)
                        Spacer()
                        Text(["8m", "4m", "✓"][step]).font(.caption.weight(.bold)).foregroundStyle(.green)
                    }
                    .padding(.horizontal, 14)
                    .frame(width: 150)
                    .transition(.opacity)
                }
            }
            .frame(height: 124)
            .onTapGesture { withAnimation(HTMLAppMotion.bouncy) { expanded.toggle() } }
            Text("Tap the island").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .animation(HTMLAppMotion.bouncy, value: expanded)
        .animation(HTMLAppMotion.fluid, value: step)
        .onAppear {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: true) { _ in
                Task { @MainActor in
                    if !expanded { expanded = true } else { step = (step + 1) % 3; if step == 0 { expanded = false } }
                }
            }
        }
        .onDisappear { timer?.invalidate(); timer = nil }
        .accessibilityLabel("Example Live Activity in the Dynamic Island")
    }
}

// MARK: - Settings

/// Settings grouped by what people actually do: create, organize, sync, system.
/// Less-used and developer controls live on their own pages.
struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("onboardingComplete") private var onboardingComplete = true
    @AppStorage("libraryLayout") private var libraryLayout = "list"
    @AppStorage("askBeforeSwitch") private var askBeforeSwitch = true
    @AppStorage("htmlapp.alwaysShowEditMicrophone") private var alwaysShowEditMicrophone = false
    @AppStorage("htmlapp.icloud.syncApps") private var iCloudSyncApps = false
    @AppStorage("htmlapp.icloud.syncData") private var iCloudSyncData = false
    @AppStorage("htmlapp.dictationEngine") private var dictationEngine = "apple"
    @AppStorage("developerMode") private var developerMode = false
    @AppStorage("htmlapp.previousOpenedVersion") private var previousOpenedVersion = ""
    @State private var showWhatsNew = false

    var body: some View {
        CompatNavigationStack {
            List {
                Section { SettingsHeroCard(appCount: store.apps.count, folderCount: store.folders.count) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)

                Section {
                    NavigationLink {
                        AIConfigurationSettingsView()
                    } label: {
                        SettingsRow("AI Provider & Forge", symbol: "sparkles", tint: .purple)
                    }
                    Picker(selection: $dictationEngine) {
                        Text("Apple Live").tag("apple")
                        Text("Record & Transcribe").tag("whisper")
                    } label: {
                        SettingsRow("Voice Dictation", symbol: "waveform", tint: .pink)
                    }
                    .compatNavigationLinkPickerStyle()
                    Toggle(isOn: $alwaysShowEditMicrophone) {
                        SettingsRow("Always Show Edit Microphone", symbol: "mic.fill", tint: .orange)
                    }
                    if HTMLAppBackendFeature.enabled {
                        // Dormant: kept for a future backend revival.
                        NavigationLink {
                            HTMLAppBackendPairingView()
                        } label: {
                            SettingsRow("Automatic Backends", symbol: "server.rack", tint: .gray)
                        }
                    }
                } header: {
                    Text("Create")
                } footer: {
                    Text(dictationEngine == "apple"
                         ? "See your words while you speak."
                         : HTMLAppOfflineSpeech.whisperAvailable
                            ? "Records first, then Whisper transcribes on this device after you let go."
                            : "Whisper needs iOS 16 or later. This device records first, then uses Apple's on-device recognizer.")
                }

                Section("Library") {
                    Picker(selection: $libraryLayout) {
                        Label("List", systemImage: "list.bullet").tag("list")
                        Label("Grid", systemImage: "square.grid.2x2").tag("grid")
                    } label: {
                        SettingsRow("Layout", symbol: "rectangle.grid.1x2.fill", tint: .blue)
                    }
                    NavigationLink {
                        LibrarySortingSettingsView()
                    } label: {
                        SettingsRow("Sorting & Organization", symbol: "arrow.up.arrow.down", tint: .indigo)
                    }
                    NavigationLink {
                        LinkedAppsSettingsView()
                    } label: {
                        SettingsRow("Linked Apps", symbol: "link", tint: .orange,
                                    detail: "Apps you allowed to use each other's data")
                    }
                    Toggle(isOn: $askBeforeSwitch) {
                        SettingsRow("Confirm App Switching", symbol: "arrow.left.arrow.right", tint: .teal)
                    }
                }

                Section {
                    Toggle(isOn: $iCloudSyncApps.animation(HTMLAppMotion.fluid)) {
                        SettingsRow("iCloud Sync", symbol: "icloud.fill", tint: .cyan)
                    }
                    .onChange(of: iCloudSyncApps) { enabled in
                        if enabled { store.requestICloudSync() }
                    }
                    if iCloudSyncApps {
                        Toggle(isOn: $iCloudSyncData) {
                            SettingsRow("Include App Data", symbol: "externaldrive.fill.badge.icloud", tint: .cyan)
                        }
                        .onChange(of: iCloudSyncData) { _ in store.requestICloudSync() }
                        Button { store.requestICloudSync() } label: {
                            SettingsRow("Sync Now", symbol: "arrow.triangle.2.circlepath", tint: .cyan)
                        }
                    }
                    NavigationLink {
                        HTMLAppDataTransferView().environmentObject(store)
                    } label: {
                        SettingsRow("Backup, Import & Transfer", symbol: "square.and.arrow.up.on.square.fill", tint: .green)
                    }
                    NavigationLink {
                        HTMLAppStorageOverview(apps: store.apps)
                    } label: {
                        SettingsRow("Storage", symbol: "internaldrive.fill", tint: .gray)
                    }
                } header: {
                    Text("Sync & Backup")
                } footer: {
                    if iCloudSyncApps {
                        Text("iCloud sync needs a compatible signing profile. Permissions and credentials never sync.")
                    }
                }

                Section("Widgets & System") {
                    NavigationLink {
                        GeneratedIntegrationsView().environmentObject(store)
                    } label: {
                        SettingsRow("Widgets & Background Tasks", symbol: "square.grid.2x2.fill", tint: .green)
                    }
                    NavigationLink {
                        RuntimeBehaviorSettingsView()
                    } label: {
                        SettingsRow("App Behavior", symbol: "slider.horizontal.3", tint: .orange)
                    }
                }

                Section("Help") {
                    Button {
                        onboardingComplete = false
                        dismiss()
                    } label: {
                        SettingsRow("Guided Tutorial", symbol: "graduationcap.fill", tint: .indigo)
                    }
                    Button { showWhatsNew = true } label: {
                        SettingsRow("What's New", symbol: "sparkles.rectangle.stack.fill", tint: .pink)
                    }
                }

                Section {
                    NavigationLink {
                        DeveloperSettingsView().environmentObject(store)
                    } label: {
                        SettingsRow("Developer", symbol: "hammer.fill", tint: .gray,
                                    detail: developerMode ? "On" : nil)
                    }
                    CompatLabeledContent("Version", value: HTMLAppReleaseNotes.compiledVersion)
                } header: {
                    Text("About")
                } footer: {
                    if !HTMLAppReleaseNotes.packagingMatchesCode && developerMode {
                        Label("Installed IPA metadata differs from the source version.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .animation(HTMLAppMotion.fluid, value: iCloudSyncApps)
            .animation(HTMLAppMotion.fluid, value: dictationEngine)
            .sheet(isPresented: $showWhatsNew) {
                HTMLAppWhatsNewView(previousVersion: previousOpenedVersion.isEmpty ? nil : previousOpenedVersion) {
                    showWhatsNew = false
                }
            }
        }
    }
}

/// iOS-Settings-style row: tinted rounded icon, title and optional detail.
struct SettingsRow: View {
    let title: String
    let symbol: String
    let tint: Color
    var detail: String?

    init(_ title: String, symbol: String, tint: Color, detail: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 29, height: 29)
                .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
                .foregroundStyle(.primary)
            if let detail {
                Spacer(minLength: 8)
                Text(detail).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 1)
    }
}

private struct SettingsHeroCard: View {
    let appCount: Int
    let folderCount: Int

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "app.badge.checkmark.fill")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(Color.indigo, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("HTMLApp").font(.headline)
                Text("\(appCount) app\(appCount == 1 ? "" : "s") · \(folderCount) folder\(folderCount == 1 ? "" : "s")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .compatNumericTransition()
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .htmlGlassCard(cornerRadius: 22)
        .padding(.vertical, 4)
    }
}

private struct LibrarySortingSettingsView: View {
    @AppStorage("librarySortMode") private var librarySortModeRaw = LibrarySortMode.alphabeticalAZ.rawValue
    @AppStorage("librarySortDateBasis") private var librarySortDateBasisRaw = LibrarySortDateBasis.modified.rawValue
    @AppStorage("libraryFoldersOnTop") private var libraryFoldersOnTop = true
    @AppStorage("libraryFavoritesOnTop") private var libraryFavoritesOnTop = true

    private var mode: LibrarySortMode { LibrarySortMode(rawValue: librarySortModeRaw) ?? .alphabeticalAZ }
    private var basisTitle: String { (LibrarySortDateBasis(rawValue: librarySortDateBasisRaw) ?? .modified).title }

    var body: some View {
        List {
            Section {
                ForEach(LibrarySortMode.allCases) { option in
                    Button {
                        withAnimation(HTMLAppMotion.bouncy) { librarySortModeRaw = option.rawValue }
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        HStack {
                            Text(option.title).foregroundStyle(.primary)
                            Spacer()
                            if option == mode {
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                    }
                }
            } header: {
                Text("Sort Apps")
            } footer: {
                Text(description)
            }
            if mode.usesDateBasis {
                Section("Date") {
                    Picker("Sort by Date", selection: $librarySortDateBasisRaw) {
                        ForEach(LibrarySortDateBasis.allCases) { basis in
                            Text(basis.title).tag(basis.rawValue)
                        }
                    }
                }
                .transition(.opacity)
            }
            Section("Grouping") {
                Toggle("Folders First", isOn: $libraryFoldersOnTop)
                Toggle("Favorites First", isOn: $libraryFavoritesOnTop)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sorting")
        .navigationBarTitleDisplayMode(.inline)
        .animation(HTMLAppMotion.fluid, value: librarySortModeRaw)
    }

    private var description: String {
        switch mode {
        case .alphabeticalAZ, .alphabeticalZA:
            return libraryFoldersOnTop
                ? "Folders are grouped above apps, then names use the selected alphabetical order."
                : "Folders and apps are mixed together and sorted by name."
        case .latestFirst:
            return "The newest items appear first using \(basisTitle.lowercased())."
        case .latestLast:
            return "The newest items appear last using \(basisTitle.lowercased())."
        case .recentlyOpened:
            return "Recently used apps appear first. New, received, imported and updated apps count as just opened, so they jump to the top."
        }
    }
}

private struct RuntimeBehaviorSettingsView: View {
    @AppStorage("closeOnFlipShake") private var closeOnFlipShake = false
    @AppStorage("htmlapp.shakeExitSeconds") private var shakeExitSeconds = 1.0
    @AppStorage("htmlapp.sourcePolicy") private var sourcePolicy = "networkFirst"

    var body: some View {
        List {
            Section {
                Toggle("Close App with Face-Down Shake", isOn: $closeOnFlipShake.animation(HTMLAppMotion.fluid))
                if closeOnFlipShake {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Shake Duration")
                            Spacer()
                            Text(shakeExitSeconds.formatted(.number.precision(.fractionLength(1))) + " s")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $shakeExitSeconds, in: 0.5...5.0, step: 0.1)
                    }
                }
            } header: {
                Text("Closing Apps")
            } footer: {
                Text("Turn the phone face down and shake it to leave a running app.")
            }
            Section {
                Picker("Online Sources", selection: $sourcePolicy) {
                    Text("Fresh online, saved offline").tag("networkFirst")
                    Text("Network only").tag("networkOnly")
                    Text("Standard browser cache").tag("standard")
                }
            } header: {
                Text("Network")
            } footer: {
                Text("Fresh loading requests current data and keeps a copy for offline use. Network only disables the offline fallback. Reopen apps after changing this.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("App Behavior")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DeveloperSettingsView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("developerMode") private var developerMode = false
    @AppStorage("htmlapp.shakeFadeEndAngle") private var shakeFadeEndAngle = 70.0
    @AppStorage("sourceRefreshDays") private var sourceRefreshDays = 3
    @AppStorage("autoApplyWebsiteUpdates") private var autoApplyWebsiteUpdates = false
    @AppStorage("webClipFullScreen") private var webClipFullScreen = true
    @AppStorage("webClipPrecomposed") private var webClipPrecomposed = false
    @AppStorage("allowJavaScript") private var allowJavaScript = true
    @AppStorage("htmlapp.previousOpenedVersion") private var previousOpenedVersion = ""
    @State private var working = false

    var body: some View {
        List {
            Section {
                Toggle("Developer Mode", isOn: $developerMode.animation(HTMLAppMotion.fluid))
            } footer: {
                Text("Shows AI logs, timings, diagnostics and build details.")
            }
            if developerMode {
                Section("Tools") {
                    NavigationLink {
                        ForgeDeveloperDiagnosticsView().environmentObject(store)
                    } label: {
                        Label("Diagnostics", systemImage: "ladybug")
                    }
                    NavigationLink {
                        AIDebugTraceView()
                    } label: {
                        Label("AI Edit Logs", systemImage: "doc.text.magnifyingglass")
                    }
                }
                Section("Websites & Sources") {
                    Toggle("Auto-Apply Website Updates", isOn: $autoApplyWebsiteUpdates)
                    Stepper("Source Cache: \(sourceRefreshDays) Days", value: $sourceRefreshDays, in: 1...30)
                    Button("Refresh External Sources") { refreshAll() }
                        .disabled(working || store.apps.isEmpty)
                    Button("Clear Source Caches", role: .destructive) { SourceCache.shared.clearAll() }
                }
                Section("Home Screen & Runtime") {
                    Toggle("Full-Screen Home Screen Apps", isOn: $webClipFullScreen)
                    Toggle("Precomposed App Icons", isOn: $webClipPrecomposed)
                    Toggle("Allow JavaScript", isOn: $allowJavaScript)
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Shake Fade Angle")
                            Spacer()
                            Text("\(Int(shakeFadeEndAngle))°").foregroundStyle(.secondary).monospacedDigit()
                        }
                        Slider(value: $shakeFadeEndAngle, in: 20...180, step: 5)
                    }
                    Button("Rebuild Saved Icons") { rebuildIcons() }
                        .disabled(working || store.apps.isEmpty)
                }
                Section("Build") {
                    CompatLabeledContent("Source Build", value: HTMLAppReleaseNotes.compiledBuild)
                    CompatLabeledContent("Installed IPA", value: HTMLAppReleaseNotes.packagedVersion)
                    CompatLabeledContent("IPA Build", value: HTMLAppReleaseNotes.packagedBuild)
                    if !previousOpenedVersion.isEmpty {
                        CompatLabeledContent("Updated From", value: previousOpenedVersion)
                    }
                    CompatLabeledContent("Saved Apps", value: "\(store.apps.count)")
                    CompatLabeledContent("Folders", value: "\(store.folders.count)")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Developer")
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if working { ProgressView().controlSize(.large) } }
    }

    private func refreshAll() {
        working = true
        Task {
            for app in store.apps { await SourceCache.shared.refresh(app: app, force: true) }
            working = false
            store.notice = "External sources refreshed."
        }
    }

    private func rebuildIcons() {
        working = true
        Task {
            await store.rebuildIcons()
            working = false
        }
    }
}
