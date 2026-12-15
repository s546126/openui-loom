import Foundation

/// Built-in zero-API-key OpenUI Lang 1.0 streaming demo scripts.
///
/// Designed so judges can launch `swift run OpenUILoomDemo` and experience all core
/// capabilities in under 30 seconds without configuring any API key.
public struct OpenUILoomDemoScript: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let openUISource: String

    public init(id: String, title: String, subtitle: String, openUISource: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.openUISource = openUISource
    }

    /// Splits `openUISource` into realistic LLM-sized streaming token chunks.
    public func tokenChunks(chunkSize: Int = 18) -> [String] {
        let size = max(1, chunkSize)
        var out: [String] = []
        var idx = openUISource.startIndex
        while idx < openUISource.endIndex {
            let next = openUISource.index(idx, offsetBy: size, limitedBy: openUISource.endIndex) ?? openUISource.endIndex
            out.append(String(openUISource[idx..<next]))
            idx = next
        }
        return out
    }

    public static let all: [OpenUILoomDemoScript] = [
        tokyoWeekend,
        metricsDashboard,
        interactiveOnboardingForm,
    ]

    // MARK: - (a) Tokyo Weekend Interactive Itinerary & Booking Action

    public static let tokyoWeekend = OpenUILoomDemoScript(
        id: "tokyo_weekend",
        title: "Tokyo Weekend",
        subtitle: "Interactive itinerary cards, status badges, accordion tips & @ToAssistant booking",
        openUISource: """
        $guests = 2
        $jrPass = true
        root = Stack([headerCard, highlightsGrid, dayPlan, tipsAccordion, bookingCard], "column", 14)

        headerCard = Card("Tokyo Weekend — 48h Express", [headerBadges, introText], "Shibuya · Yanaka · TeamLab · Tsukiji", "accent")
        headerBadges = Row([b1, b2, b3], 8, null, true)
        b1 = Badge("Dec 19–21", "accent")
        b2 = Badge("2 Travelers", "green")
        b3 = Tag("Native Loom Core Animation", "purple")
        introText = Markdown("Curated **zero-friction** weekend loop balancing sunrise markets, contemporary digital art, and late-night ramen in *Shinjuku*.")

        highlightsGrid = Grid([m1, m2, m3], 3, 10)
        m1 = Metric("Est. Budget", "$680", "All-in / person", "green")
        m2 = Metric("Transit", "Suica IC", "14 rides", "info")
        m3 = Metric("Walk Score", "9.6 / 10", "18 km total", "purple")

        dayPlan = Card("Itinerary Schedule", [dayList], "Tap any booking action below to confirm")
        dayList = List([s1, s2, s3, s4])
        s1 = ListItem("08:30 · Tsukiji Outer Market", "Tamagoyaki, uni bowls & single-origin pour-over", "¥3,200", "Sat AM")
        s2 = ListItem("13:00 · teamLab Borderless (Azabudai)", "Timed entry — book 48h ahead", "¥4,400", "Sat PM")
        s3 = ListItem("19:30 · Omoide Yokocho & Golden Gai", "Charcoal yakitori alley + jazz listening bar", "¥6,500", "Sat Eve")
        s4 = ListItem("10:00 · Yanaka Ginza & Nezu Shrine", "Old-town wooden alleys & vermilion torii gates", "Free", "Sun AM")

        tipsAccordion = Accordion([tip1, tip2])
        tip1 = AccordionItem("Airport Express & IC Card Tip", [tip1Callout], true)
        tip1Callout = Callout("Add Suica in Apple Wallet before landing", "Skips ticket kiosks at Haneda T3 and taps directly onto Keikyu Line.", "info")
        tip2 = AccordionItem("Rainy-Day Backup", [tip2Text], false)
        tip2Text = Text("Swap Yanaka walk for Mori Art Museum (Roppongi Hills 53F) + Shimokitazawa vintage arcades.", "body")

        bookingCard = Card("Quick Booking Preferences", [guestSlider, jrSwitch, Divider(), actionButtons], "Live Loom state slots")
        guestSlider = Slider($guests, 1, 6, 1, "Travelers", "guests")
        jrSwitch = Switch($jrPass, "Include Haneda Express + Suica pre-load", "jrPass")
        actionButtons = Buttons([bookBtn, altBtn, mapBtn])
        bookBtn = Button("Confirm & Reserve Itinerary", Action([@ToAssistant("Book the Tokyo Weekend itinerary with my selected traveler count and Suica option", {city: "Tokyo", tier: "express"})]), "primary")
        altBtn = Button("Swap Day 2 to Kamakura", Action([@ToAssistant("Replace Sunday morning with a Kamakura coastal day trip")]), "secondary")
        mapBtn = Button("Open Tokyo Rail Map", Action([@OpenUrl("https://www.jreast.co.jp/multi/en/")]), "ghost")
        """
    )

    // MARK: - (b) Live Metrics Dashboard with Native Loom Charts & Tabs

    public static let metricsDashboard = OpenUILoomDemoScript(
        id: "metrics_dashboard",
        title: "Metrics Dashboard",
        subtitle: "Loom native Core Animation charts, ChartPreview scrubber, ChartLegend & Tabs",
        openUISource: """
        $activeTab = 0
        root = Stack([topBar, kpiGrid, mainTabs], "column", 14)

        topBar = Card("OpenUI-Loom Telemetry (sample data)", [topBadges], "Illustrative mock metrics for the demo, not live measurements; run `openui-loom-cli bench-stream` for real numbers", "info")
        topBadges = Row([tb1, tb2, tb3], 8, null, true)
        tb1 = Badge("Sandbox: .untrusted", "green")
        tb2 = Badge("Native Core Animation", "accent")
        tb3 = Tag("No explicit unsafe Swift", "purple")

        kpiGrid = Grid([k1, k2, k3], 3, 10)
        k1 = Metric("Active Sessions", "14,820", "+18.4% WoW", "green")
        k2 = Metric("P95 Compile", "1.4 ms", "-0.6 ms", "info")
        k3 = Metric("Frame Budget", "99.8%", "0 dropped frames", "purple")

        mainTabs = Tabs([overviewTab, breakdownTab, slaTab], $activeTab)

        overviewTab = TabItem("Overview", [trafficLine, sparkCard])
        trafficLine = LineChart("Daily Active Streams vs Completed Renders", ["Dec 8", "Dec 9", "Dec 10", "Dec 11", "Dec 12", "Dec 13", "Dec 14"], [
          {id: "streams", name: "Streams", color: "#2481cc", values: [8400, 9200, 10150, 11400, 12900, 13650, 14820]},
          {id: "completed", name: "Completed", color: "#34C759", values: [8120, 8950, 9910, 11120, 12610, 13400, 14610]}
        ], true)
        sparkCard = Card("Latency Sparkline (ms)", [latSpark, budgetProg])
        latSpark = Sparkline([2.4, 2.1, 1.9, 1.8, 1.6, 1.5, 1.4], "#AF52DE", "7-day P95 compile latency")
        budgetProg = Progress(94, "Monthly GPU Frame Headroom", 100, "green")

        breakdownTab = TabItem("Breakdown", [channelBar, enginePie])
        channelBar = BarChart("Renders by Component Category", ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], [
          {id: "charts", name: "Charts", color: "#2481cc", values: [420, 510, 590, 640, 720, 680, 790]},
          {id: "forms", name: "Forms", color: "#FF9500", values: [310, 340, 390, 410, 480, 430, 520]}
        ], false)
        enginePie = PieChart("Workload Distribution", [
          {name: "Core Animation", value: 58, color: "#2481cc"},
          {name: "Metal Shaders", value: 24, color: "#AF52DE"},
          {name: "Native Controls", value: 18, color: "#34C759"}
        ], "100%")

        slaTab = TabItem("Regions & SLA", [regionTable, exportBtn])
        regionTable = Table(["Region", "P50 (ms)", "P95 (ms)", "Status"], [
          ["us-west-2 (SJC)", "0.7", "1.3", "Healthy"],
          ["eu-central-1 (FRA)", "0.8", "1.5", "Healthy"],
          ["ap-northeast-1 (NRT)", "0.9", "1.6", "Healthy"]
        ], "Edge telemetry — last 24h")
        exportBtn = Button("Ask Assistant for Anomaly Report", Action([@ToAssistant("Analyze the P95 compile latency trend across regions")]), "primary")
        """
    )

    // MARK: - (c) Multi-Step Interactive Form (State-Preserving While Streaming)

    public static let interactiveOnboardingForm = OpenUILoomDemoScript(
        id: "interactive_form",
        title: "Interactive Form",
        subtitle: "Fill inputs live during streaming — Loom $ state slots preserve edits & focus",
        openUISource: """
        $projectName = "openui-loom"
        $maintainerEmail = ""
        $track = "renderer"
        $gpuTier = "metal"
        $targetDate = "2026-12-20"
        $maxNodes = 2000
        $strictSandbox = true
        $publicMit = true
        $notes = ""

        root = Stack([heroBanner, submissionForm], "column", 14)

        heroBanner = Callout("Try typing while this form is still streaming!", "Every field below is backed by a deterministic Loom $ state slot. Incoming tokens never wipe your input or reset your selections.", "success")

        submissionForm = Form("buildathon_entry", [
          step1Title,
          fcProject,
          fcEmail,
          Divider("Track & Engine"),
          fcTrack,
          fcGpu,
          fcDate,
          Divider("Sandbox & License"),
          nodesSlider,
          sandboxSwitch,
          mitCheckbox,
          fcNotes,
          Divider(),
          formActions
        ])

        step1Title = Title("Burn The Chat — Buildathon Entry", 2)

        fcProject = FormControl("Project Name", projectInput, "Published SwiftPM repository name", true)
        projectInput = Input($projectName, "e.g. openui-loom", "text", "projectName")

        fcEmail = FormControl("Maintainer Email", emailInput, "Used for buildathon judging updates", true)
        emailInput = Input($maintainerEmail, "you@example.com", "email", "maintainerEmail")

        fcTrack = FormControl("Submission Track", trackSelect, "Pick the primary OpenUI Buildathon category")
        trackSelect = Select($track, [tOpt1, tOpt2, tOpt3], "Choose track", "track")
        tOpt1 = SelectItem("renderer", "Renderer / Firestarter")
        tOpt2 = SelectItem("library", "Component Library")
        tOpt3 = SelectItem("agent", "Agentic Workflow")

        fcGpu = FormControl("Rendering Backend", gpuRadio)
        gpuRadio = RadioGroup($gpuTier, [
          {value: "metal", label: "Core Animation + Metal (Telegram Loom)"},
          {value: "hybrid", label: "Loom + AppKit Native Controls"}
        ], null, "gpuTier")

        fcDate = FormControl("Target Demo Date", dateInput)
        dateInput = DatePicker($targetDate, "YYYY-MM-DD", "targetDate")

        nodesSlider = Slider($maxNodes, 200, 5000, 100, "Untrusted Sandbox Max Nodes", "maxNodes")
        sandboxSwitch = Switch($strictSandbox, "Enforce Loom .untrusted sandbox policy", "strictSandbox")
        mitCheckbox = Checkbox($publicMit, "Release under MIT Open Source License", "publicMit")

        fcNotes = FormControl("Demo Video Notes", notesArea, "Optional 60-second walkthrough notes")
        notesArea = TextArea($notes, "Key highlights to show judges...", 3, "notes")

        formActions = Buttons([submitBtn, resetBtn])
        submitBtn = Button("Submit Entry to Assistant", Action([@ToAssistant("Review and submit my Burn The Chat OpenUI Buildathon entry", {event: "burn-the-chat-2026"})]), "primary")
        resetBtn = Button("Reset Defaults", Action([@Reset($projectName, $maintainerEmail, $track, $gpuTier, $maxNodes, $strictSandbox, $publicMit, $notes)]), "secondary")
        """
    )
}
