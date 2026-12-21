import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.plasma5support as P5Support
import "Api.js" as Api

PlasmoidItem {
    id: root
    // The sheets live in the full representation, so they report their file dialogs here. The popup
    // must stay open while a dialog holds the focus.
    property bool filePickerOpen: false
    hideOnWindowDeactivate: !filePickerOpen

    // Global Spinner connector
    property bool spinnerLoading: false


    // Connection settings live in KConfig (contents/config/main.xml), so they survive a
    // plasmashell restart and can be set by any KDE tool, not only by this sheet.
    readonly property int configuredPort: Plasmoid.configuration.port || 8770
    readonly property string connectionMode: {
        var value = Plasmoid.configuration.connection
        return (value === 1 || value === "socket" || value === "Socket") ? "socket" : "port"
    }
    readonly property string configuredSocket: Plasmoid.configuration.socketPath || ""
    // Loopback channel the widget itself talks to; in socket mode the daemon publishes an
    // ephemeral port, which the launcher reports back.
    // 0 until the launcher reports the published port: in socket mode there is no port to guess,
    // so the widget must not fire requests at the default one and paint an offline banner first.
    property int activePort: connectionMode === "socket" ? 0 : configuredPort
    // Port the widget itself talks to; 0 = no channel yet (socket mode before the endpoint line).
    readonly property int channelPort: activePort > 0
                                       ? activePort
                                       : (connectionMode === "socket" ? 0 : configuredPort)
    // Configured port, for the Settings field and the endpoint text.
    readonly property int backendPort: activePort > 0 ? activePort : configuredPort
    readonly property string backendEndpointText: {
        if (connectionMode === "socket") {
            var path = configuredSocket.length > 0 ? configuredSocket
                                                   : "$XDG_RUNTIME_DIR/knews-curator/knewsd.sock"
            return channelPort > 0
                ? i18n("unix socket %1 — widget channel 127.0.0.1:%2", path, channelPort)
                : i18n("unix socket %1", path)
        }
        return i18n("127.0.0.1:%1", backendPort)
    }
    readonly property var prefs: serverPrefs

    // ------------------------------------------------------------- data state
    property var feeds: []
    property var folders: []
    property string exportDir: ""
    property var counts: ({ "unread": 0, "starred": 0, "all": 0, "feeds": 0 })
    property var serverPrefs: ({
        "reader_theme": "auto", "serif": 0, "font_scale": 100, "line_height": 160,
        "auto_mark_read": 1, "refresh_minutes": 30, "open_external": 0
    })
    property var items: []
    property int totalItems: 0
    property bool moreItems: false
    // Row the keyboard is on. It lives here so the popup, the window and the reader agree on it.
    property int currentRow: 0
    property bool loadingItems: false
    // The query the rows on screen belong to, and the one a request is out for. A list refresh
    // for the same view must not blank the pane (that is the startup blink); only a real
    // navigation to a different view clears it.
    property string shownQuery: ""
    property string inflightQuery: ""
    property int itemRequestId: 0
    property bool stateLoading: false
    property string view: "unread"
    property int selectedFeedId: 0
    property string selectedFolder: ""
    property string searchText: ""
    property var article: null
    property int currentItemId: 0
    property bool readerOpen: false
    property bool backendUp: false
    // The widget is the supervisor, not a one-shot launcher: when a load fails it re-arms itself
    // with exponential backoff until the daemon answers again. "Stop backend" is sticky until the
    // user starts it again, so the supervisor never fights an explicit decision.
    property bool backendStoppedByUser: false
    // Was the backend ever healthy in this widget instance? Distinguishes "still starting" from
    // "died under a running widget", which is what the status strip reports.
    property bool backendEverUp: false
    // Newer release, if the (opt-in, 24 h throttled) update check found one.
    property string updateVersion: ""
    property string updateUrl: ""
    property bool updateNotified: false
    property bool iconsRunning: false
    property int iconsDone: 0
    property int iconsTotal: 0
    // Release details dialog. Notes are fetched on demand: the strip must not wait for the API.
    property bool updateDialogOpen: false
    property string updateNotes: ""
    property string updatePublished: ""
    property bool updateNotesLoading: false
    // A manual or daily check is in flight; the Settings card shows a spinner for it.
    property bool updateChecking: false
    property string updateNotesError: ""
    property int supervisorAttempts: 0
    readonly property int supervisorInterval: Math.min(60000,
                                                      5000 * Math.pow(2, Math.min(supervisorAttempts, 4)))
    property string statusMessage: ""
    property string notice: ""
    // Set while a mark-all sweep can still be undone from the notice banner.
    property var undoMarkAll: null
    property bool refreshRunning: false
    property bool addFeedOpen: false
    property string addFeedFolder: ""
    property bool settingsOpen: false
    property bool confirmMarkAllOpen: false

    // ---------------------------------------------------------- reader palette
    readonly property string readerTheme: prefs.reader_theme || "auto"
    readonly property color readBg: readerTheme === "sepia" ? "#f4ecd8"
                                     : readerTheme === "dark" ? "#16181c"
                                     : readerTheme === "light" ? "#fbfbf9"
                                     : Kirigami.Theme.backgroundColor
    readonly property color readFg: readerTheme === "sepia" ? "#3b3226"
                                     : readerTheme === "dark" ? "#d7dae0"
                                     : readerTheme === "light" ? "#1b1b1b"
                                     : Kirigami.Theme.textColor
    readonly property color readLink: readerTheme === "auto" ? Kirigami.Theme.linkColor : "#3d7dd8"
    readonly property bool serifPref: (prefs.serif | 0) === 1
    readonly property int fontScale: prefs.font_scale || 100
    readonly property real bodyFontSize: Math.round(Kirigami.Units.gridUnit * 0.92 * fontScale / 100)
    // Qt resolves one family name; a CSS-style fallback list silently falls back to sans.
    readonly property string chosenFamily: prefs.font_family || ""
    readonly property string bodyFamily: chosenFamily.length > 0
                                         ? chosenFamily
                                         : (serifPref ? "Noto Serif" : "Noto Sans")
    readonly property int readerPadding: prefs.reader_padding || 100

    // Writes in flight that change many rows (Api.busyRoutes); the views show the busy dialog.
    property int busyCount: 0
    property string busyKind: ""
    readonly property var busyHandler: function (kind, delta) {
        if (delta > 0)
            root.busyKind = kind
        root.busyCount = Math.max(0, root.busyCount + delta)
    }

    // ------------------------------------------------------------------ wiring
    Component.onCompleted: {
        Api.addBusyHandler(busyHandler)
        if (channelPort > 0) {
            Api.setPort(channelPort)
            loadState()
        }
        // A store install has no installer: the widget starts the backend it ships. The script
        // answers /api/health first, so this is a no-op when a daemon already runs.
        backendLauncher.start()
        restoreUpdate()
        updateTimer.start()
    }

    // The widget is the supervisor: when it goes away, so does the daemon it started.
    // bootstrap.sh refuses to touch a backend it did not start (e.g. the systemd unit), and the
    // daemon also reaps itself after KNEWS_IDLE_EXIT seconds without a request.
    // Only the instance that started the daemon stops it. A second client (a duplicate widget)
    // adopts the running daemon, and stopping that on exit used to take the
    // panel widget offline until its supervisor noticed.
    Component.onDestruction: {
        Api.removeBusyHandler(busyHandler)
        if (backendLauncher.startedHere)
            backendLauncher.stop()
    }

    // ------------------------------------------------------------- update check
    // Opt-in, one request per 24 h, and it must never surface an error: offline, rate limited or
    // parsing garbage all mean "say nothing". The widget never installs anything; the update
    // button opens the release page.
    readonly property string installedVersion: {
        var meta = Plasmoid.metaData
        return (meta && meta.version) ? String(meta.version) : ""
    }

    function versionParts(text) {
        var parts = String(text).replace(/^v/, "").split(/[.+-]/)
        var out = []
        for (var i = 0; i < 3; i++)
            out.push(parseInt(parts[i] || "0", 10) || 0)
        return out
    }

    function versionNewer(candidate, current) {
        var a = versionParts(candidate)
        var b = versionParts(current)
        for (var i = 0; i < 3; i++) {
            if (a[i] > b[i])
                return true
            if (a[i] < b[i])
                return false
        }
        return false
    }

    function releaseUrl(version) {
        return "https://github.com/motangpuar/kde-widget-rss-reader/releases/tag/v" + version
    }

    // The check result is persisted: a found update must not disappear when plasmashell restarts,
    // and the 24 h throttle means the next check may be a day away.
    function restoreUpdate() {
        var known = Plasmoid.configuration.availableVersion || ""
        if (known.length === 0 || known === Plasmoid.configuration.skippedVersion
                || !versionNewer(known, installedVersion))
            return
        updateVersion = known
        updateUrl = releaseUrl(known)
        console.info("newscurator update: showing", known, "installed", installedVersion)
    }

    function setUpdateState(version) {
        if (version !== updateVersion)
            updateNotes = ""
        updateVersion = version
        Plasmoid.configuration.availableVersion = version
        updateUrl = version.length > 0 ? releaseUrl(version) : ""
    }

    function checkForUpdate(force) {
        if (!Plasmoid.configuration.updateCheck || installedVersion.length === 0)
            return
        var now = Math.floor(Date.now() / 1000)
        if (!force && now - (Plasmoid.configuration.updateCheckedAt || 0) < 86400)
            return
        var xhr = new XMLHttpRequest()
        updateChecking = true
        // No custom headers: the widget does not need them and they would only add preflight noise.
        xhr.open("GET", "https://api.github.com/repos/motangpuar/kde-widget-rss-reader/releases/latest")
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return
            updateChecking = false
            if (xhr.status !== 200)
                return
            var data = null
            try {
                data = JSON.parse(xhr.responseText)
            } catch (err) {
                return
            }
            var latest = String(data.tag_name || "").replace(/^v/, "")
            if (latest.length === 0)
                return
            // One greppable line: "ran but nothing appeared" is otherwise invisible in the journal.
            console.info("newscurator update check: latest", latest, "installed", installedVersion)
            Plasmoid.configuration.updateCheckedAt = now
            if (latest === Plasmoid.configuration.skippedVersion
                    || !versionNewer(latest, installedVersion)) {
                setUpdateState("")
                return
            }
            setUpdateState(latest)
            updateUrl = String(data.html_url || releaseUrl(latest))
            announceUpdate()
        }
        xhr.send()
    }

    // One desktop notification per widget load, and only when notify-send exists: the store has no
    // notification API for applets, and a missing helper must not turn into an error message.
    function announceUpdate() {
        if (updateNotified || updateVersion.length === 0)
            return
        updateNotified = true
        var title = shellQuote(i18n("News Curator %1 is available", updateVersion))
        var body = shellQuote(i18n("Open Settings in the widget to update, or press Update in the list."))
        var script = "command -v notify-send >/dev/null 2>&1 || exit 0; "
            + "exec notify-send -a \"News Curator\" -i newscurator -- " + title + " " + body
        notifyDataSource.connectSource("sh -c " + shellQuote(script))
    }

    function shellQuote(text) {
        return "'" + String(text).replace(/'/g, "'\\''") + "'"
    }

    function skipUpdate() {
        if (updateVersion.length > 0)
            Plasmoid.configuration.skippedVersion = updateVersion
        setUpdateState("")
    }

    function showUpdate() {
        if (updateVersion.length === 0)
            return
        updateDialogOpen = true
        if (updateNotes.length > 0 || updateNotesLoading)
            return
        fetchReleaseNotes(updateVersion)
    }

    function fetchReleaseNotes(version) {
        updateNotesLoading = true
        updateNotesError = ""
        var xhr = new XMLHttpRequest()
        xhr.open("GET", "https://api.github.com/repos/motangpuar/kde-widget-rss-reader/releases/tags/v"
                        + version)
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return
            updateNotesLoading = false
            if (xhr.status !== 200) {
                updateNotesError = i18n("Could not load the release notes.")
                return
            }
            var data = null
            try {
                data = JSON.parse(xhr.responseText)
            } catch (err) {
                updateNotesError = i18n("Could not load the release notes.")
                return
            }
            updateNotes = String(data.body || "")
            updatePublished = String(data.published_at || "")
            if (data.html_url)
                updateUrl = String(data.html_url)
        }
        xhr.send()
    }

    // Qt.openUrlExternally can report false in a bare plasmoid session; xdg-open is the fallback.
    function openUpdate() {
        var target = updateUrl.length > 0 ? updateUrl : releaseUrl(updateVersion)
        if (target.length === 0)
            return
        if (Qt.openUrlExternally(target))
            return
        notifyDataSource.connectSource("xdg-open " + shellQuote(target))
    }

    // ---------------------------------------------------------------- window
    // "Open in a window" moves the view from the popup into a window of this same instance. Both
    // read the same properties, so nothing has to be handed over, probed or kept in step.
    property var newsWindow: null
    readonly property bool windowOpen: newsWindow !== null
    readonly property bool windowLoading: newsWindow !== null && !newsWindow.ready
    readonly property var config: Plasmoid.configuration

    // The widget's keyboard shortcut (Configure → Keyboard Shortcuts) opens the window, or closes it
    // when it is in front. A click on the panel icon still opens the popup.
    activationTogglesExpanded: false
    Connections {
        target: Plasmoid
        function onActivated() {
            if (root.newsWindow && root.newsWindow.active)
                root.closeWindow()
            else
                root.openWindow()
        }
    }

    Component {
        id: windowComponent
        NewsWindow {}
    }

    // Deferred: the button that asks for the window is destroyed when the view moves.
    function openWindow() {
        Qt.callLater(root.createWindow)
    }

    function createWindow() {
        if (newsWindow) {
            showWindow()
            return
        }
        newsWindow = windowComponent.createObject(root, {
            "applet": root,
            "width": config.windowWidth || Kirigami.Units.gridUnit * 62,
            "height": config.windowHeight || Kirigami.Units.gridUnit * 44
        })
        if (!newsWindow) {
            showNotice(i18n("Could not open a window"))
            return
        }
        showWindow()
        if (Plasmoid.formFactor !== PlasmaCore.Types.Planar)
            root.expanded = false
    }

    function showWindow() {
        if (!newsWindow)
            return
        if (newsWindow.visibility === Window.Hidden || newsWindow.visibility === Window.Minimized)
            newsWindow.show()
        newsWindow.raise()
        newsWindow.requestActivate()
    }

    // The shortcut list, one window per applet, made on first use.
    property var keyboardWindow: null
    Component {
        id: keyboardComponent
        KeyboardHelp {}
    }
    function showKeyboardHelp() {
        if (!keyboardWindow)
            keyboardWindow = keyboardComponent.createObject(root)
        keyboardWindow.show()
        keyboardWindow.raise()
        keyboardWindow.requestActivate()
    }

    function closeWindow() {
        var closing = newsWindow
        if (!closing)
            return
        if (closing.visibility === Window.Windowed) {
            config.windowWidth = closing.width
            config.windowHeight = closing.height
        }
        newsWindow = null
        closing.destroy()
    }

    // Star toggles applied locally before the server answers; cleared when fresh rows arrive.
    property var starOverrides: ({})
    // Ids the server reports as starred. Merged under the local overrides so a star set in the
    // window instance, in the reader, or by another client shows up without reloading the rows.
    property var serverStars: ({})

    // ------------------------------------------------------------ icons
    function refreshIcons() {
        if (!backendUp)
            return
        Api.request("POST", "/api/icons/refresh", {}, function (status, data) {
            if (status !== 200) {
                showNotice(i18n("Could not start the icon refresh"))
                return
            }
            iconsRunning = true
            showNotice(i18n("Redownloading source icons…"))
            iconsPollTimer.restart()
        })
    }

    function setBackendConnection(mode, port, socketPath) {
        backendStoppedByUser = false
        supervisorAttempts = 0
        Plasmoid.configuration.connection = mode === "socket" ? 1 : 0
        if (port > 0)
            Plasmoid.configuration.port = port
        Plasmoid.configuration.socketPath = socketPath || ""
        statusMessage = i18n("Restarting the feed backend…")
        backendLauncher.restart()
    }

    function backendAction(action) {
        if (action === "stop") {
            backendStoppedByUser = true
            backendLauncher.stop()
            backendUp = false
            statusMessage = i18n("Backend stopped. It starts again when this widget reloads.")
            return
        }
        backendStoppedByUser = false
        supervisorAttempts = 0
        statusMessage = i18n("Restarting the feed backend…")
        backendLauncher.restart()
    }

    BackendLauncher {
        id: backendLauncher
        port: root.configuredPort
        connectionMode: root.connectionMode
        socketPath: root.configuredSocket
        onEndpoint: (port, socket, transport) => {
            if (port > 0)
                root.activePort = port
        }
        onFinished: (state) => {
            // bootstrap.sh prints its endpoint line only after /api/health answered, so the first
            // sync can run now; the retry timer stays as a fallback and stops on the first success.
            if (state === "running") {
                statusMessage = i18n("Starting the feed backend…")
                backendRetry.restart()
                root.loadState()
            } else if (state === "already") {
                backendRetry.restart()
                root.loadState()
            } else if (state === "no-python") {
                root.backendStoppedByUser = true
                statusMessage = i18n("Python 3 is required for the feed backend. "
                                     + "Install python3, then reopen this widget.")
            } else if (state === "missing") {
                root.backendStoppedByUser = true
                statusMessage = i18n("This package has no bundled backend — "
                                     + "install the full release instead.")
            } else {
                statusMessage = i18n("Could not start the feed backend. "
                                     + "See ~/.cache/knews-curator/knewsd.log")
            }
        }
    }

    // Silent death (OOM kill, session teardown, a crash) used to leave the widget offline until
    // the next plasmashell load: the retry poll below is only armed after a successful spawn.
    // This timer is the supervisor. bootstrap.sh answers /api/health first, so calling start()
    // again is a cheap no-op when a daemon is already up.
    Timer {
        id: backendSupervisor
        interval: root.supervisorInterval
        repeat: true
        running: !root.backendUp && !root.backendStoppedByUser
        onTriggered: {
            Api.expire()
            if (backendLauncher.busy)
                return
            root.supervisorAttempts = Math.min(root.supervisorAttempts + 1, 8)
            root.statusMessage = root.supervisorAttempts > 1
                ? i18n("Backend offline — retrying (attempt %1).", root.supervisorAttempts)
                : i18n("Backend offline — restarting it.")
            backendLauncher.start()
        }
    }

    // Polls /api/state while the icon repair runs, then reloads so the new favicons are used.
    Timer {
        id: iconsPollTimer
        interval: 1500
        repeat: true
        onTriggered: {
            Api.request("GET", "/api/state", null, function (status, data) {
                if (status !== 200 || !data) {
                    iconsPollTimer.stop()
                    iconsRunning = false
                    return
                }
                var icons = data.icons || {}
                root.iconsDone = icons.done || 0
                root.iconsTotal = icons.total || 0
                iconsRunning = !!icons.running
                if (!iconsRunning) {
                    iconsPollTimer.stop()
                    root.loadState()
                    showNotice(i18n("Source icons refreshed"))
                }
            })
        }
    }

    // First check ~20 s after load (never in the middle of the startup repaint), then the
    // throttle inside checkForUpdate() decides.
    Timer {
        id: updateTimer
        interval: 20000
        onTriggered: root.checkForUpdate(false)
    }

    P5Support.DataSource {
        id: notifyDataSource
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            notifyDataSource.disconnectSource(sourceName)
        }
    }

    // Detection, not recovery: the 60 s sync is too slow to notice an OOM kill, and the supervisor
    // below only arms once backendUp is false. One local health call every 15 s costs nothing and
    // keeps worst-case recovery under 20 s (detect <= 15 s + first backoff 5 s).
    Timer {
        id: backendHealth
        interval: 15000
        repeat: true
        running: root.backendUp
        property int ticks: 0
        onTriggered: {
            Api.expire()
            // Every fourth probe is the full sync, so a healthy backend gets one poll, not two.
            if (++ticks % 4 === 0) {
                root.loadState(false)
                return
            }
            // /api/state instead of /api/health: same liveness answer, plus counts and the starred
            // ids, so a star toggled in another instance lands here within one poll.
            Api.request("GET", "/api/state", null, function (status, data) {
                if (status === 200 && data) {
                    root.counts = data.counts || root.counts
                    var stars = {}
                    var ids = data.stars || []
                    for (var si = 0; si < ids.length; ++si)
                        stars[String(ids[si])] = true
                    root.serverStars = stars
                    return
                }
                root.fail(status)
                // The port may have changed under us (another client restarted the daemon).
                // bootstrap answers /api/health first, so this adopts the live daemon and reports
                // its endpoint immediately instead of leaving stale thumbnail URLs behind.
                if (!backendLauncher.busy && !root.backendStoppedByUser)
                    backendLauncher.start()
            })
        }
    }

    // The bootstrap waits for the daemon itself; this timer only re-syncs the UI with it.
    Timer {
        id: backendRetry
        interval: 2500
        repeat: true
        running: false
        onTriggered: {
            if (backendRetry.attempts++ >= 8)
                backendRetry.stop()
            root.loadState()
        }
        property int attempts: 0
        onRunningChanged: if (running) attempts = 0
    }

    onChannelPortChanged: {
        Api.setPort(channelPort)
        // The endpoint line usually lands right after a successful sync; re-reading the state then
        // only repaints the same rows. Reload only when the previous port was wrong/offline.
        if (!root.backendUp && root.channelPort > 0)
            root.loadState()
    }

    Timer {
        id: noticeTimer
        interval: 9000
        onTriggered: { root.notice = ""; root.undoMarkAll = null }
    }

    Timer {
        // Only while offline: it adopts a backend that another instance started. backendHealth does
        // the sync while the backend is up.
        id: syncTimer
        interval: 60000
        repeat: true
        running: !root.backendUp
        onTriggered: {
            Api.expire()
            root.loadState(false)
        }
    }

    Timer {
        id: refreshPollTimer
        interval: 1200
        repeat: true
        running: root.refreshRunning
        onTriggered: root.pollRefresh()
    }

    Timer {
        id: searchTimer
        interval: 350
        onTriggered: root.loadItems(true)
    }

    // ------------------------------------------------------------------- state
    function fail(status) {
        backendUp = false
        statusMessage = status === 0
            ? i18n("Backend offline — starting it, this takes a moment.")
            : i18n("Backend error (HTTP %1).", status)
    }

    function loadState(reloadItems) {
        if (stateLoading)
            return
        stateLoading = true
        Api.request("GET", "/api/state", null, function (status, data) {
            stateLoading = false
            if (status === 200 && data) {
                backendUp = true
                backendEverUp = true
                statusMessage = ""
                supervisorAttempts = 0
                backendRetry.stop()
                feeds = data.feeds || []
                folders = data.folders || []
                counts = data.counts || root.counts
                var stars = {}
                var ids = data.stars || []
                for (var si = 0; si < ids.length; ++si)
                    stars[String(ids[si])] = true
                serverStars = stars
                exportDir = data.export_dir || root.exportDir
                serverPrefs = data.prefs || root.serverPrefs
                refreshRunning = !!(data.refresh && data.refresh.running)
                if (reloadItems !== false)
                    loadItems(true)
            } else {
                fail(status)
            }
        })
    }

    function itemQuery() {
        var query = "view=" + Api.encode(view)
        if (selectedFeedId > 0)
            query += "&feed=" + selectedFeedId
        else if (selectedFolder)
            query += "&folder=" + Api.encode(selectedFolder)
        if (searchText)
            query += "&q=" + Api.encode(searchText)
        return query
    }

    function loadItems(reset) {
        var query = itemQuery()
        if (reset !== false) {
            // Duplicate triggers are the normal case at startup (initial load, endpoint report,
            // retry poll, 60 s sync); collapse them into one request.
            if (loadingItems && inflightQuery === query)
                return
            if (query !== shownQuery) {
                // Real navigation: the old rows belong to another feed or search term.
                items = []
                totalItems = 0
                currentRow = 0
            }
        } else {
            if (loadingItems || !moreItems || items.length === 0 || query !== shownQuery)
                return
        }
        loadingItems = true
        inflightQuery = query
        // Switching views while a request is out must not let the older answer land: only the
        // newest request owns loadingItems, totalItems and the rows.
        var requestId = ++root.itemRequestId
        // A reload of the same view asks for as many rows as it shows, so the list keeps its length
        // and scroll position. The next page starts after the last row, not at an offset: reading an
        // item removes it from the unread view and would shift every offset.
        var limit = reset !== false && query === shownQuery
                  ? Math.max(60, Math.min(400, items.length)) : 60
        var path = "/api/items?limit=" + limit + "&" + query
        if (reset === false) {
            var last = items[items.length - 1]
            path += "&before=" + last.published + "," + last.id
        }
        Api.request("GET", path, null, function (status, data) {
            if (requestId !== root.itemRequestId)
                return
            loadingItems = false
            inflightQuery = ""
            if (status !== 200 || !data) {
                fail(status)
                return
            }
            backendUp = true
            totalItems = data.total || 0
            moreItems = !!data.more
            // Server data is authoritative again: local star overrides have served their purpose.
            reconcileStarOverrides(data.items || [])
            if (reset === false && query === shownQuery)
                items = items.concat(data.items || [])
            else {
                items = data.items || []
                shownQuery = query
            }
        })
    }

    function loadMore() {
        loadItems(false)
    }

    function selectSmart(name) {
        view = name
        selectedFeedId = 0
        selectedFolder = ""
        readerOpen = false
        loadItems(true)
    }

    function selectFeed(id) {
        selectedFeedId = id
        selectedFolder = ""
        view = "unread"
        readerOpen = false
        loadItems(true)
    }

    function selectFolder(folder) {
        selectedFolder = folder
        selectedFeedId = 0
        view = "unread"
        readerOpen = false
        loadItems(true)
    }

    // Opens the article before or after the current one. A reload can drop the open article from the
    // unread view; the row it had then holds its successor.
    function openAdjacent(step) {
        var row = -1
        for (var i = 0; i < items.length; ++i) {
            if (items[i].id === currentItemId)
                row = i
        }
        var target = row >= 0 ? row + step : (step > 0 ? currentRow : currentRow - 1)
        if (target >= items.length - 5)
            loadMore()
        if (target < 0 || target >= items.length) {
            showNotice(step > 0 ? i18n("This is the last article") : i18n("This is the first article"))
            return
        }
        openItem(items[target].id)
    }

    function openItem(id) {
        currentItemId = id
        for (var i = 0; i < items.length; ++i) {
            if (items[i].id === id)
                currentRow = i
        }
        if ((prefs.open_external | 0) === 1) {
            var row = itemById(id)
            if (row && row.url)
                Qt.openUrlExternally(row.url)
            return
        }
        readerOpen = true
        article = null
        var readParam = (prefs.auto_mark_read | 0) === 1 ? "&read=1" : ""
        Api.request("GET", "/api/item?id=" + id + readParam, null, function (status, data) {
            // The user opened another article, or closed the reader, before this one arrived.
            var current = id === currentItemId && readerOpen
            if (status !== 200 || !data) {
                if (status === 0)
                    fail(status)
                if (current) {
                    readerOpen = false
                    showNotice(i18n("Could not open that article"))
                }
                return
            }
            backendUp = true
            if (current)
                article = data
            if ((prefs.auto_mark_read | 0) === 1) {
                markLocalRead(id)
                refreshCounts()
            }
        })
    }

    function itemById(id) {
        for (var i = 0; i < items.length; ++i) {
            if (items[i].id === id)
                return items[i]
        }
        return null
    }

    // How far the reader got in an article, 0 to 100. The list row shows it; the reader
    // returns to it on the next open.
    function saveProgress(id, percent) {
        var copy = items.slice()
        for (var i = 0; i < copy.length; ++i) {
            if (copy[i].id === id && (copy[i].progress | 0) < percent) {
                copy[i].progress = percent
                items = copy
                break
            }
        }
        Api.request("POST", "/api/item", { "id": id, "progress": percent }, function (status) {
            if (status === 0)
                fail(status)
        })
    }

    function markLocalRead(id) {
        var copy = items.slice()
        for (var i = 0; i < copy.length; ++i) {
            if (copy[i].id === id)
                copy[i].read = 1
        }
        items = copy
    }

    function refreshCounts() {
        Api.request("GET", "/api/state", null, function (status, data) {
            if (status === 200 && data) {
                counts = data.counts || counts
                feeds = data.feeds || feeds
                refreshRunning = !!(data.refresh && data.refresh.running)
            }
        })
    }

    // One place that moves the star state for the list row and the open article. `article` is a
    // plain JS object, so it is republished as a copy: mutating it in place never re-evaluates the
    // bindings in ReaderView.
    // Drop an override once the server agrees with it (the arriving rows carry the state), keep it
    // while a request may still be in flight, and give up after 15 s so a failed write cannot pin a
    // wrong star forever.
    function reconcileStarOverrides(rows) {
        var keys = Object.keys(starOverrides)
        if (keys.length === 0)
            return
        var server = {}
        for (var i = 0; i < rows.length; ++i)
            server[String(rows[i].id)] = rows[i].starred === 1
        var next = {}
        var now = Date.now()
        for (var k = 0; k < keys.length; ++k) {
            var key = keys[k]
            var entry = starOverrides[key]
            if (now - entry.at > 15000)
                continue
            if (server[key] !== undefined && server[key] === entry.value)
                continue
            next[key] = entry
        }
        starOverrides = next
    }

    function applyStar(id, value) {
        // List rows read the override map; the model is untouched, so no delegate is rebuilt and
        // the scroll position cannot move.
        var overrides = {}
        for (var key in starOverrides)
            overrides[key] = starOverrides[key]
        overrides[String(id)] = { "value": value === 1, "at": Date.now() }
        starOverrides = overrides
        if (article && article.id === id) {
            var next = {}
            for (var key in article)
                next[key] = article[key]
            next.starred = value
            article = next
        }
    }

    function toggleStar(id, starred) {
        // Optimistic: the row and the reader repaint on the click, the request reconciles after.
        applyStar(id, starred ? 0 : 1)
        Api.request("POST", "/api/item", { "id": id, "starred": !starred }, function (status, data) {
            if (status !== 200) {
                applyStar(id, starred ? 1 : 0)
                showNotice(i18n("Could not update the star"))
                return
            }
            counts = (data && data.counts) || counts
        })
    }

    function setRead(id, read) {
        Api.request("POST", "/api/item", { "id": id, "read": read }, function (status) {
            if (status === 200) {
                loadItems(true)
                refreshCounts()
            }
        })
    }

    // Snapshot of what the pending confirmation would touch, so the prompt can name it.
    readonly property string scopeLabel: {
        var scope = selectedFeedId > 0 ? feedTitle(selectedFeedId)
                                       : (selectedFolder || i18n("every feed"))
        return searchText.length > 0 ? i18n("%1 matching “%2”", scope, searchText) : scope
    }
    // Unread items in the scope; -1 when only the server can count them (a search outside the
    // unread view).
    readonly property int scopeUnread: {
        if (view === "unread")
            return totalItems
        if (searchText.length > 0)
            return -1
        if (selectedFeedId <= 0 && !selectedFolder)
            return counts.unread || 0
        var sum = 0
        for (var i = 0; i < feeds.length; ++i) {
            if (selectedFeedId > 0 ? feeds[i].id === selectedFeedId
                                   : feeds[i].folder === selectedFolder)
                sum += feeds[i].unread || 0
        }
        return sum
    }

    function feedTitle(id) {
        for (var i = 0; i < feeds.length; ++i)
            if (feeds[i].id === id)
                return feeds[i].title || feeds[i].url
        return i18n("this feed")
    }

    function requestMarkAll() {
        if (scopeUnread === 0) {
            showNotice(i18n("Nothing to mark read"))
            return
        }
        confirmMarkAllOpen = true
    }

    function markAllRead() {
        var body = selectedFeedId > 0 ? { "feed": selectedFeedId }
                 : selectedFolder ? { "folder": selectedFolder } : {}
        if (searchText.length > 0)
            body.q = searchText
        confirmMarkAllOpen = false
        Api.request("POST", "/api/mark-all", body, function (status, data) {
            if (status !== 200 || !data) {
                fail(status)
                return
            }
            loadItems(true)
            refreshCounts()
            if (data.changed > 0) {
                // Undo restores exactly these rows, not items that were read before the sweep.
                undoMarkAll = data.ids ? { "ids": data.ids } : null
                showNotice(data.changed === 1 ? i18n("Marked 1 item read")
                                              : i18n("Marked %1 items read", data.changed))
            } else {
                undoMarkAll = null
                showNotice(i18n("Nothing left to mark read"))
            }
        })
    }

    function undoMarkAllRead() {
        if (!undoMarkAll)
            return
        Api.request("POST", "/api/mark-unread", undoMarkAll, function (status, data) {
            undoMarkAll = null
            if (status !== 200 || !data) {
                fail(status)
                return
            }
            loadItems(true)
            refreshCounts()
            showNotice(data.changed === 1 ? i18n("Restored 1 unread item")
                                          : i18n("Restored %1 unread items", data.changed))
        })
    }

    function startRefresh() {
        Api.request("POST", "/api/refresh", selectedFeedId > 0 ? { "feed": selectedFeedId } : {},
                    function (status, data) {
            if (status === 200 && data) {
                refreshRunning = !!(data.status && data.status.running)
                backendUp = true
            } else {
                fail(status)
            }
        })
    }

    function pollRefresh() {
        Api.request("GET", "/api/refresh/status", null, function (status, data) {
            if (status !== 200 || !data)
                return
            refreshRunning = !!data.running
            if (!data.running) {
                showNotice(i18n("Feed refreshed.."))
                loadState(true)
                if (article)
                    loadItems(true)
            }
        })
    }

    function reextractCurrent() {
        if (!currentItemId)
            return
        var id = currentItemId
        var previous = article
        article = null
        Api.request("POST", "/api/extract", { "id": id }, function (status, data) {
            if (status === 200 && data) {
                if (id === currentItemId)
                    article = data
                loadItems(true)
                return
            }
            if (status === 0)
                fail(status)
            if (id === currentItemId)
                article = previous
            showNotice(i18n("Could not reload that article"))
        })
    }

    // Two preferences can belong to one control (family + serif), so allow a batch write.
    function setPrefs(values) {
        var merged = {}
        for (var k in prefs)
            merged[k] = prefs[k]
        for (var k2 in values)
            merged[k2] = values[k2]
        serverPrefs = merged
        Api.request("POST", "/api/prefs", { "prefs": values }, function (status, data) {
            if (status === 200 && data)
                serverPrefs = data.prefs
        })
    }

    function setPref(key, value) {
        var patch = {}
        patch[key] = value
        var merged = {}
        for (var k in prefs)
            merged[k] = prefs[k]
        for (var j in patch)
            merged[j] = patch[j]
        serverPrefs = merged
        Api.request("POST", "/api/prefs", { "prefs": patch }, function (status, data) {
            if (status === 200 && data)
                serverPrefs = data.prefs
        })
    }

    function addFeed(url, folder) {
        if (!url)
            return
        addFeedOpen = false
        statusMessage = i18n("Adding %1…", url)
        Api.request("POST", "/api/feeds", { "url": url, "folder": folder }, function (status, data) {
            spinnerLoading = false
            if (status === 200 && data) {
                statusMessage = ""
                loadState(true)
            } else {
                statusMessage = (data && data.error) ? data.error : i18n("Could not add feed.")
                addFeedOpen = true
            }
        })
    }

    function deleteFeed(id) {
        var title = ""
        for (var i = 0; i < feeds.length; ++i) {
            if (feeds[i].id === id)
                title = feeds[i].title || feeds[i].url
        }
        Api.request("POST", "/api/feeds/delete", { "id": id }, function (status, data) {
            if (status !== 200) {
                root.showNotice(i18n("Could not remove %1", title))
                return
            }
            if (root.selectedFeedId === id) {
                root.selectedFeedId = 0
                root.currentItemId = 0
                root.readerOpen = false
                root.loadItems(true)
            }
            root.loadState(false)
            root.showNotice(i18n("Removed %1", title))
        })
    }

    function feedIcon(feedId) {
        for (var i = 0; i < feeds.length; ++i) {
            if (feeds[i].id === feedId)
                return feeds[i].icon || ""
        }
        return ""
    }

    function showNotice(text) {
        notice = text || ""
        if (notice.length > 0)
            noticeTimer.restart()
    }

    function importOpml(text) {
        settingsOpen = false
        Api.request("POST", "/api/opml", { "opml": text }, function (status, data) {
            spinnerLoading = false
            if (status !== 200 || !data) {
                showNotice(i18n("OPML import failed. Check the file and try again."))
                return
            }
            var entries = data.imported || []
            var ok = 0
            var failures = []
            for (var i = 0; i < entries.length; i++) {
                if (entries[i].error)
                    failures.push(entries[i].url)
                else
                    ok++
            }
            if (failures.length === 0) {
                showNotice(i18n("Imported %1 feeds.", ok))
            } else {
                showNotice(i18np("Imported %1 feed. Failed: ", "Imported %1 feeds. Failed: ", ok)
                           .arg(ok) + failures.slice(0, 3).join(", ")
                           + (failures.length > 3 ? i18n(" and %1 more", failures.length - 3) : ""))
            }
            loadState(true)
        })
    }

    function selectedTitle() {
        if (selectedFeedId > 0) {
            for (var i = 0; i < feeds.length; ++i) {
                if (feeds[i].id === selectedFeedId)
                    return feeds[i].title
            }
        }
        if (selectedFolder)
            return selectedFolder
        return view === "starred" ? i18n("Starred") : view === "all" ? i18n("All items") : i18n("Unread")
    }

    // ------------------------------------------------------------- presentation
    toolTipMainText: i18n("News Curator")
    toolTipSubText: backendUp ? i18np("%1 unread item", "%1 unread items", counts.unread)
                              : i18n("Backend offline")

    compactRepresentation: MouseArea {
        id: compactArea
        implicitWidth: Kirigami.Units.iconSizes.smallMedium
        implicitHeight: Kirigami.Units.iconSizes.smallMedium
        onClicked: root.expanded = !root.expanded

        Kirigami.Icon {
            anchors.fill: parent
            source: "newscurator"
            active: compactArea.containsMouse
        }
        Rectangle {
            visible: root.counts.unread > 0
            anchors.right: parent.right
            anchors.top: parent.top
            width: Math.max(height, badgeLabel.implicitWidth + 4)
            height: Math.round(Kirigami.Units.gridUnit * 0.75)
            radius: height / 2
            color: Kirigami.Theme.highlightColor
            Text {
                id: badgeLabel
                anchors.centerIn: parent
                color: Kirigami.Theme.highlightedTextColor
                font.pixelSize: Math.round(parent.height * 0.7)
                text: root.counts.unread > 99 ? "99+" : root.counts.unread
            }
        }
    }

    fullRepresentation: Item {
        implicitWidth: Kirigami.Units.gridUnit * 62
        implicitHeight: Kirigami.Units.gridUnit * 36
        Layout.minimumWidth: Kirigami.Units.gridUnit * 24
        Layout.minimumHeight: Kirigami.Units.gridUnit * 16

        Loader {
            anchors.fill: parent
            focus: true
            active: !root.windowOpen
            sourceComponent: MainView {
                applet: root
                windowed: false
            }
        }

        ColumnLayout {
            anchors.centerIn: parent
            width: parent.width * 0.8
            visible: root.windowOpen
            spacing: Kirigami.Units.smallSpacing

            PlasmaComponents3.BusyIndicator {
                Layout.alignment: Qt.AlignHCenter
                visible: root.windowLoading
                running: visible
                implicitWidth: Kirigami.Units.iconSizes.large
                implicitHeight: implicitWidth
            }
            Kirigami.Icon {
                Layout.alignment: Qt.AlignHCenter
                visible: !root.windowLoading
                source: "window-new"
                implicitWidth: Kirigami.Units.iconSizes.huge
                implicitHeight: implicitWidth
                opacity: 0.4
            }
            Text {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                color: Kirigami.Theme.textColor
                text: root.windowLoading ? i18n("Opening the window…")
                                         : i18n("News Curator is open in a window.")
            }
            RowLayout {
                visible: !root.windowLoading
                Layout.alignment: Qt.AlignHCenter
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents3.Button {
                    text: i18n("Show window")
                    icon.name: "window"
                    onClicked: root.showWindow()
                }
                PlasmaComponents3.Button {
                    text: i18n("Move back here")
                    icon.name: "window-close"
                    onClicked: root.closeWindow()
                }
            }
        }
    }
}
