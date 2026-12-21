import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3
import "Api.js" as Api

Item {
    id: listRoot

    // Global Spinner State
    property bool spinnerLoading: false

    property var items: []
    property int total: 0
    property int currentItemId: 0
    property string view: "unread"
    property bool loading: false
    property bool refreshRunning: false
    property string searchText: ""
    // The search field only exists while it is in use: an always-present field pushed the list
    // down and made the header read as a form instead of a toolbar.
    property bool searchOpen: false
    property bool backendUp: true
    // Distinguishes "never came up yet" from "was up and died": the second case is the one that
    // used to look like a hang, and it is the one worth a restart button.
    property bool backendEverUp: false
    property bool backendStopped: false
    // True while the supervisor still believes the backend can come back: the centred block then
    // shows a spinner instead of a static warning.
    property bool backendRetrying: false
    // A spinner on an empty pane should not flicker for a local answer, so the first paint waits.
    property bool initialLoadingVisible: false
    // Star toggles are painted from this map, never by rewriting the row array: replacing the
    // model rebuilds every delegate, which is what made the list flicker and move on every click.
    // main.qml clears it once fresh data arrives from the server.
    property var starOverrides: ({})
    // Starred ids reported by the daemon state, merged under the local overrides.
    property var serverStars: ({})
    // Offset to restore when the row array is replaced without a navigation. A JS array model
    // resets the view on every reassignment, which is what sent the list back to the top after a
    // refresh or a star click.
    property real restoreContentY: 0
    // The palette accent, scaled once so it survives as a small glyph. The theme in use has a
    // pale highlight (167,167,193) that is invisible on a white list, so a light theme darkens the
    // accent and a dark theme lifts it. Derived from textColor, which is always readable by
    // definition, instead of guessing from a background role.
    readonly property color starAccent: {
        var c = Kirigami.Theme.highlightColor
        var t = Kirigami.Theme.textColor
        var lightTheme = (0.2126 * t.r + 0.7152 * t.g + 0.0722 * t.b) < 0.5
        return lightTheme ? Qt.darker(c, 1.9) : Qt.lighter(c, 1.55)
    }
    // The list is shown in a window already, so it offers no button to open one.
    property bool windowed: false
    // Set by the update check in main.qml; empty means "nothing to say".
    property string updateVersion: ""
    property string statusMessage: ""
    property var iconFor: null
    // Article rows grow with the reader-independent text size preference; the whole widget scales
    // off one multiplier so the title, the meta line and the summary keep their relative weights.
    property real textScale: 1.0

    function feedIcon(feedId) {
        return iconFor ? (iconFor(feedId) || "") : ""
    }

    // ------------------------------------------------------------- scope helpers
    function isFeedScope() {
        return selectedFeedId > 0
    }

    // The button carries the icon of whatever is being listed, so the current source is readable
    // without opening the menu.
    function scopeIconName() {
        if (isFeedScope())
            return ""
        if (selectedFolder.length > 0)
            return "folder"
        if (view === "starred")
            return "rating"
        if (view === "all")
            return "view-list-details"
        return "mail-unread"
    }

    function scopeIconSource() {
        if (!isFeedScope())
            return ""
        var uri = feedIcon(selectedFeedId)
        return uri.length > 0 ? uri : ""
    }

    function scopeFallbackIconName() {
        return isFeedScope() && feedIcon(selectedFeedId).length === 0 ? "application-rss+xml" : ""
    }

    function folderFeeds(name) {
        var out = []
        for (var i = 0; i < feeds.length; ++i) {
            if (String(feeds[i].folder || "") === name)
                out.push(feeds[i])
        }
        return out
    }

    function looseFeedList() {
        return folderFeeds("")
    }

    function feedUnread(feed) {
        return typeof feed.unread === "number" ? feed.unread : 0
    }

    function folderUnread(name) {
        var list = folderFeeds(name)
        var sum = 0
        for (var i = 0; i < list.length; ++i)
            sum += feedUnread(list[i])
        return sum
    }

    function isSmartSelected(kind) {
        return selectedFeedId === 0 && selectedFolder.length === 0 && view === kind
    }

    // The rows of the source menu are rebuilt on every open (a Repeater delegate must be an Item
    // and a submenu is a Popup, so they are created in JS), but the Menu itself lives as long as
    // the widget. Destroying a Menu while its delegates are bound makes Plasma's own Menu.qml
    // evaluate `parent.width` on a null parent, which is the "Cannot read property 'width' of
    // null" flood this replaced.
    PlasmaComponents3.Menu { id: scopeMenu }
    // Bookkeeping for the generated rows: the object plus what it selects, so the bold state can be
    // updated in place instead of rebuilding the menu.
    property var scopeMenuRows: []
    property string scopeStructureKey: ""

    function newMenuObject(source, parent) {
        var obj = Qt.createQmlObject("import QtQuick; import org.kde.plasma.components as PC3; "
                                     + source, parent)
        return obj
    }

    function trackRow(obj, kind, value) {
        scopeMenuRows.push({ "obj": obj, "kind": kind, "value": value })
        return obj
    }

    function clearScopeMenu() {
        if (scopeMenu.opened)
            scopeMenu.close()
        for (var i = scopeMenuRows.length - 1; i >= 0; --i) {
            var row = scopeMenuRows[i]
            if (row && row.obj)
                row.obj.destroy()
        }
        scopeMenuRows = []
        scopeStructureKey = ""
    }

    // What the menu is built from. Selection is not part of it: it only changes bold state, which
    // updates in place. Rebuilding a menu with a folder submenu re-creates the submenu popup, and
    // Plasma's Menu.qml logs a delegate TypeError when that happens, so the rebuild stays rare.
    function scopeStructure() {
        var parts = []
        for (var i = 0; i < folders.length; ++i)
            parts.push("d:" + folders[i])
        var loose = looseFeedList()
        for (var j = 0; j < loose.length; ++j) {
            var feed = loose[j]
            parts.push("f:" + feed.id + ":" + (feed.title || feed.url) + ":" + feedIcon(feed.id))
        }
        return parts.join("|")
    }

    function rowSelected(kind, value) {
        if (kind === "view")
            return isSmartSelected(value)
        if (kind === "feed")
            return selectedFeedId === Number(value)
        if (kind === "folder")
            return selectedFolder === value
        return false
    }

    function refreshScopeBold() {
        for (var i = 0; i < scopeMenuRows.length; ++i) {
            var row = scopeMenuRows[i]
            if (row && row.obj && row.kind)
                row.obj.font.bold = rowSelected(row.kind, row.value)
        }
    }

    function addSourceRow(menu, text, iconName, iconSource, bold, kind, value) {
        var row = newMenuObject("PC3.MenuItem { }", menu)
        row.text = text
        row.icon.name = iconName
        row.icon.source = iconSource
        row.font.bold = bold
        row.triggered.connect(function () { listRoot.sourceSelected(kind, value) })
        if (menu === scopeMenu)
            trackRow(row, kind, value)
        menu.addItem(row)
    }

    function addSourceSeparator(menu) {
        var separator = newMenuObject("PC3.MenuSeparator { }", menu)
        if (menu === scopeMenu)
            trackRow(separator, "", "")
        menu.addItem(separator)
    }

    function addFolderSubmenu(menu, name) {
        var sub = newMenuObject("PC3.Menu { }", menu)
        sub.title = name
        sub.icon.name = "folder"

        var head = newMenuObject("PC3.MenuItem { }", sub)
        head.text = i18n("Everything in %1", name)
        head.icon.name = "folder-open"
        head.font.bold = selectedFolder === name
        head.triggered.connect(function () { listRoot.sourceSelected("folder", name) })
        if (menu === scopeMenu)
            trackRow(head, "folder", name)
        sub.addItem(head)

        var list = folderFeeds(name)
        if (list.length > 0)
            sub.addItem(newMenuObject("PC3.MenuSeparator { }", sub))
        for (var i = 0; i < list.length; ++i) {
            var feed = list[i]
            var uri = feedIcon(feed.id)
            var row = newMenuObject("PC3.MenuItem { }", sub)
            row.text = feed.title || feed.url
            row.icon.name = uri.length > 0 ? "" : "application-rss+xml"
            row.icon.source = uri
            row.font.bold = selectedFeedId === feed.id
            row.triggered.connect((function (id) {
                return function () { listRoot.sourceSelected("feed", String(id)) }
            })(feed.id))
            sub.addItem(row)
        }

        // addMenu() wraps the Menu in a generated row that carries the title and icon.
        menu.addMenu(sub)
    }

    function openSources() {
        var structure = scopeStructure()
        if (structure !== scopeStructureKey) {
            clearScopeMenu()
            buildScopeMenu()
            scopeStructureKey = structure
        } else {
            refreshScopeBold()
        }
        // Left edge under the button: a centred popup is what made the old menu hard to read.
        scopeMenu.popup(sourceButton, 0, sourceButton.height)
    }

    function buildScopeMenu() {
        addSourceRow(scopeMenu, i18n("Unread"), "mail-unread", "", isSmartSelected("unread"),
                     "view", "unread")
        addSourceRow(scopeMenu, i18n("Starred"), "rating", "", isSmartSelected("starred"),
                     "view", "starred")
        addSourceRow(scopeMenu, i18n("All items"), "view-list-details", "", isSmartSelected("all"),
                     "view", "all")
        if (folders.length > 0)
            addSourceSeparator(scopeMenu)
        for (var i = 0; i < folders.length; ++i)
            addFolderSubmenu(scopeMenu, String(folders[i]))
        var loose = looseFeedList()
        if (loose.length > 0)
            addSourceSeparator(scopeMenu)
        for (var j = 0; j < loose.length; ++j) {
            var feed = loose[j]
            var uri = feedIcon(feed.id)
            addSourceRow(scopeMenu, feed.title || feed.url,
                         uri.length > 0 ? "" : "application-rss+xml", uri,
                         selectedFeedId === feed.id, "feed", String(feed.id))
        }
    }

    property string selectionTitle: ""
    property string thumbBase: ""
    property int selectedFeedId: 0
    property string selectedFolder: ""
    property var feeds: []
    property var folders: []

    // Row the keyboard is on, owned by the applet root.
    property int currentRow: 0
    // The focus ring shows after a key press and goes away on a click.
    property bool keyboardUsed: false
    readonly property bool searchShown: searchField.visible
    readonly property bool searchFocused: searchField.activeFocus

    function takeFocus() {
        itemView.forceActiveFocus()
    }

    function openSearch() {
        searchOpen = true
        searchField.forceActiveFocus()
    }

    function closeSearch() {
        searchOpen = false
        searchField.text = ""
        takeFocus()
    }

    function rowLabel(item, starred) {
        var parts = [item.title]
        if (item.read === 0)
            parts.push(i18n("unread"))
        if (starred)
            parts.push(i18n("starred"))
        if (item.feed_title)
            parts.push(item.feed_title)
        if (item.author)
            parts.push(item.author)
        if (item.published > 0)
            parts.push(Api.longDate(item.published))
        return parts.join(", ")
    }

    signal rowMoved(int index)
    signal readToggled(int id, bool read)
    signal itemActivated(int id)
    signal starToggled(int id, bool starred)
    signal viewRequested(string view)
    signal searchChanged(string text)
    signal refreshRequested()
    signal markAllRequested()
    signal addFeedRequested()
    signal settingsRequested()
    signal sourceSelected(string kind, string value)
    signal loadMoreRequested()
    onItemsChanged: {
        if (items.length === 0) {
            restoreContentY = 0
            return
        }
        var target = restoreContentY
        Qt.callLater(function () {
            var maxY = Math.max(0, itemView.contentHeight - itemView.height)
            itemView.contentY = Math.min(target, maxY)
            itemView.currentIndex = Math.min(listRoot.currentRow, itemView.count - 1)
        })
    }

    Timer {
        id: initialSpinnerDelay
        interval: 250
        repeat: false
        running: listRoot.loading && listRoot.items.length === 0
        onTriggered: listRoot.initialLoadingVisible = true
    }
    onLoadingChanged: if (!loading) initialLoadingVisible = false

    signal restartRequested()
    signal windowRequested()
    signal updateRequested()
    signal updateSkipRequested()

    Rectangle {
        anchors.fill: parent
        color: Kirigami.Theme.backgroundColor
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // Header. Plasma applets own their chrome, so this is a flat bar, not a ToolBar: one
        // navigation control (the scope), the count, one primary action (refresh) and an overflow
        // menu for the rest — five equal icon buttons is what made the bar read as clutter.
        Item {
            id: header
            Layout.fillWidth: true
            Layout.leftMargin: Kirigami.Units.smallSpacing
            Layout.rightMargin: Kirigami.Units.smallSpacing
            Layout.topMargin: Kirigami.Units.smallSpacing
            implicitHeight: Math.round(Kirigami.Units.gridUnit * 1.9)

            RowLayout {
                anchors.fill: parent
                spacing: Kirigami.Units.smallSpacing

                // Navigation: a button that is only as wide as its content, so the bar is not one
                // stretched control. Icon, name, then the chevron inline after the text.
                PlasmaComponents3.ToolButton {
                    id: sourceButton
                    objectName: "source-button"
                    implicitHeight: parent.height
                    leftPadding: Kirigami.Units.smallSpacing
                    rightPadding: Kirigami.Units.smallSpacing
                    
                    enabled: listRoot.total > 0
                    Layout.fillWidth: true
                    Layout.minimumWidth: Kirigami.Units.gridUnit * 6
                    Layout.preferredWidth: sourceContent.implicitWidth + leftPadding + rightPadding
                    Layout.maximumWidth: Layout.preferredWidth

                    text: listRoot.selectionTitle

                    icon.name: listRoot.scopeIconName().length > 0
                               ? listRoot.scopeIconName()
                               : listRoot.scopeFallbackIconName()
                    icon.source: listRoot.scopeIconSource()
                    onClicked: listRoot.openSources()
                    PlasmaComponents3.ToolTip { text: i18n("Filter by folder or source") }

                    contentItem: RowLayout {
                        id: sourceContent
                        spacing: Kirigami.Units.smallSpacing / 2

                        Kirigami.Icon {
                            visible: sourceButton.icon.source.toString().length > 0
                                     || sourceButton.icon.name.length > 0
                            source: sourceButton.icon.source.toString().length > 0
                                    ? sourceButton.icon.source : sourceButton.icon.name
                            implicitWidth: Kirigami.Units.iconSizes.small
                            implicitHeight: implicitWidth
                            opacity: sourceButton.enabled ? 1 : 0.5
                        }
                        Text {
                            text: sourceButton.text
                            color: Kirigami.Theme.textColor
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.78)
                            elide: Text.ElideRight
                            Layout.maximumWidth: sourceButton.width - Kirigami.Units.gridUnit * 2
                        }
                        // The chevron sits right after the label: this is a menu, not a plain button.
                        Kirigami.Icon {
                            source: "arrow-down"
                            implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.6)
                            implicitHeight: implicitWidth
                            opacity: sourceButton.enabled ? 0.7 : 0.4
                        }
                    }
                }

                // Count follows the button instead of floating in the middle of the bar.
                // Unread count of the current scope: quiet chip, never loose floating text.
                Rectangle {
                    visible: listRoot.total > 0
                    implicitWidth: Math.max(countLabel.implicitWidth + Kirigami.Units.smallSpacing * 2,
                                            Math.round(Kirigami.Units.gridUnit * 1.1))
                    implicitHeight: Math.round(Kirigami.Units.gridUnit * 0.95)
                    radius: implicitHeight / 2
                    color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                   Kirigami.Theme.textColor.b, 0.1)
                    Text {
                        id: countLabel
                        Accessible.role: Accessible.StaticText
                        Accessible.name: i18np("%1 article", "%1 articles", listRoot.total)
                        anchors.centerIn: parent
                        text: listRoot.total
                        color: Kirigami.Theme.textColor
                        opacity: 0.8
                        font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.66)
                    }
                }

                Item { Layout.fillWidth: true }

                // Global Spinner to be used by others
                PlasmaComponents3.BusyIndicator {
                    Layout.alignment: Qt.AlignVCenter
                    visible: loading || spinnerLoading
                    running: loading || spinnerLoading
                    implicitWidth: Kirigami.Units.iconSizes.smallMedium
                    implicitHeight: implicitWidth
                }

                // One icon per action, in a stable order: search, mark read, refresh, add, settings.
                PlasmaComponents3.ToolButton {
                    text: i18n("Search")
                    icon.name: "edit-find"
                    display: AbstractButton.IconOnly
                    enabled: listRoot.total > 0
                    implicitHeight: parent.height
                    onClicked: listRoot.searchShown ? listRoot.closeSearch() : listRoot.openSearch()
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
                PlasmaComponents3.ToolButton {
                    text: i18n("Mark everything here read…")
                    icon.name: "mail-mark-read"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    enabled: listRoot.total > 0
                    onClicked: listRoot.markAllRequested()
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
                PlasmaComponents3.ToolButton {
                    text: listRoot.refreshRunning ? i18n("Refreshing…") : i18n("Refresh feeds")
                    icon.name: "view-refresh"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    enabled: listRoot.total > 0
                    onClicked: listRoot.refreshRequested()
                    visible: !listRoot.refreshRunning
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
                PlasmaComponents3.BusyIndicator {
                    implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.9)
                    implicitHeight: implicitWidth
                    Layout.alignment: Qt.AlignVCenter
                    running: visible
                    visible: listRoot.refreshRunning
                }
                PlasmaComponents3.ToolButton {
                    text: i18n("Add feed")
                    icon.name: "list-add"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: listRoot.addFeedRequested()
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
                PlasmaComponents3.ToolButton {
                    text: i18n("Open in a window")
                    visible: !listRoot.windowed
                    icon.name: "window-new"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: listRoot.windowRequested()
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
                PlasmaComponents3.ToolButton {
                    text: i18n("Settings")
                    icon.name: "settings-configure"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: listRoot.settingsRequested()
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
            }
        }

        PlasmaComponents3.TextField {
            id: searchField
            Layout.fillWidth: true
            Layout.leftMargin: Kirigami.Units.smallSpacing
            Layout.rightMargin: Kirigami.Units.smallSpacing
            Layout.bottomMargin: Kirigami.Units.smallSpacing
            visible: listRoot.searchOpen || listRoot.searchText.length > 0
            placeholderText: i18n("Search articles…")
            text: listRoot.searchText
            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
            onTextChanged: listRoot.searchChanged(text)
            Accessible.name: i18n("Search articles")
            onAccepted: {
                listRoot.searchOpen = false
                listRoot.takeFocus()
            }
            Keys.onDownPressed: listRoot.takeFocus()
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: Kirigami.Theme.textColor
            opacity: 0.12
        }

        // Backend / update strip. Hidden while everything is fine, so a healthy widget gains no
        // chrome and no layout shift; when the daemon died silently this is the only place that
        // says so and offers the way out.
        Rectangle {
            id: statusStrip
            readonly property bool backendProblem: !listRoot.backendUp
            readonly property bool hasUpdate: listRoot.updateVersion.length > 0
            visible: backendProblem || hasUpdate
            Layout.fillWidth: true
            implicitHeight: visible
                            ? stripLayout.implicitHeight + Kirigami.Units.smallSpacing * 2 : 0
            color: backendProblem
                   ? Qt.rgba(Kirigami.Theme.negativeTextColor.r, Kirigami.Theme.negativeTextColor.g,
                             Kirigami.Theme.negativeTextColor.b, 0.14)
                   : Qt.rgba(Kirigami.Theme.highlightColor.r, Kirigami.Theme.highlightColor.g,
                             Kirigami.Theme.highlightColor.b, 0.16)

            RowLayout {
                id: stripLayout
                anchors.fill: parent
                anchors.leftMargin: Kirigami.Units.smallSpacing
                anchors.rightMargin: Kirigami.Units.smallSpacing * 2
                spacing: Kirigami.Units.smallSpacing

                Kirigami.Icon {
                    source: statusStrip.backendProblem ? "process-stop" : "cloud-download"
                    implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.8)
                    implicitHeight: implicitWidth
                }

                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    color: Kirigami.Theme.textColor
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                    text: {
                        if (statusStrip.backendProblem) {
                            if (listRoot.backendStopped)
                                return i18n("Backend stopped — the widget starts it again on reload.")
                            if (listRoot.backendEverUp)
                                return i18n("Backend stopped responding — restarting…")
                            return listRoot.statusMessage.length > 0
                                   ? listRoot.statusMessage
                                   : i18n("Starting the feed backend…")
                        }
                        return i18n("News Curator %1 is available.", listRoot.updateVersion)
                    }
                }

                PlasmaComponents3.ToolButton {
                    // Offered after an explicit Stop too: pressing it is the user changing their
                    // mind, and main.qml clears the sticky flag on restart.
                    visible: statusStrip.backendProblem
                    icon.name: "view-refresh"
                    text: i18n("Restart")
                    display: AbstractButton.TextBesideIcon
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                    onClicked: listRoot.restartRequested()
                    PlasmaComponents3.ToolTip { text: i18n("Restart the feed backend now") }
                }

                PlasmaComponents3.ToolButton {
                    visible: statusStrip.hasUpdate
                    icon.name: "cloud-download"
                    text: i18n("Update")
                    display: AbstractButton.TextBesideIcon
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                    onClicked: listRoot.updateRequested()
                    PlasmaComponents3.ToolTip { text: i18n("Open the release page") }
                }

                PlasmaComponents3.ToolButton {
                    text: i18n("Skip this version")
                    visible: statusStrip.hasUpdate
                    icon.name: "dialog-cancel"
                    display: AbstractButton.IconOnly
                    onClicked: listRoot.updateSkipRequested()
                    PlasmaComponents3.ToolTip { text: parent.text }
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ListView {
                id: itemView
                anchors.fill: parent
                clip: true
                // The Plasma scroll bar is an overlay; without a margin the last characters of a
                // title sit underneath it.
                rightMargin: Kirigami.Units.smallSpacing + Kirigami.Units.gridUnit * 0.6
                model: listRoot.items
                spacing: 1
                boundsBehavior: Flickable.StopAtBounds
                cacheBuffer: 4000
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                activeFocusOnTab: true
                focus: true
                // Rows move on keys only. The built-in following would pull the list back to the
                // current row whenever the rows are replaced.
                keyNavigationEnabled: false
                highlightFollowsCurrentItem: false
                currentIndex: listRoot.currentRow
                Accessible.role: Accessible.List
                Accessible.name: listRoot.selectionTitle

                function moveTo(index) {
                    if (count === 0)
                        return
                    var row = Math.max(0, Math.min(count - 1, index))
                    listRoot.keyboardUsed = true
                    listRoot.rowMoved(row)
                    currentIndex = row
                    positionViewAtIndex(row, ListView.Contain)
                }

                Connections {
                    target: listRoot
                    function onCurrentRowChanged() {
                        if (listRoot.currentRow < itemView.count) {
                            itemView.currentIndex = listRoot.currentRow
                            itemView.positionViewAtIndex(listRoot.currentRow, ListView.Contain)
                        }
                    }
                }

                Keys.onPressed: (event) => {
                    if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
                        return
                    var row = count > 0 ? listRoot.items[currentIndex] : undefined
                    var page = Math.max(1, Math.floor(height * count / Math.max(1, contentHeight)) - 1)
                    switch (event.key) {
                    case Qt.Key_Down:
                    case Qt.Key_J:
                        // The first key only shows where the focus is.
                        moveTo(listRoot.keyboardUsed ? currentIndex + 1 : currentIndex)
                        break
                    case Qt.Key_Up:
                    case Qt.Key_K:
                        moveTo(listRoot.keyboardUsed ? currentIndex - 1 : currentIndex)
                        break
                    case Qt.Key_PageDown:
                        moveTo(currentIndex + page)
                        break
                    case Qt.Key_PageUp:
                        moveTo(currentIndex - page)
                        break
                    case Qt.Key_Home:
                        moveTo(0)
                        break
                    case Qt.Key_End:
                        moveTo(count - 1)
                        break
                    case Qt.Key_Return:
                    case Qt.Key_Enter:
                    case Qt.Key_Space:
                        if (!row)
                            return
                        listRoot.keyboardUsed = true
                        listRoot.itemActivated(row.id)
                        break
                    case Qt.Key_S:
                        if (!row)
                            return
                        listRoot.starToggled(row.id, currentItem.starred)
                        break
                    case Qt.Key_M:
                        if (!row)
                            return
                        listRoot.readToggled(row.id, row.read === 1)
                        break
                    case Qt.Key_B:
                        if (!row || !row.url)
                            return
                        Qt.openUrlExternally(row.url)
                        break
                    default:
                        return
                    }
                    event.accepted = true
                }

                onContentYChanged: {
                    // A model reset reports offset 0 with no delegates; that is not a scroll and
                    // must not overwrite the offset the restore uses.
                    if (count > 0 || contentY > 0)
                        listRoot.restoreContentY = contentY
                    if (contentY + height > contentHeight - Kirigami.Units.gridUnit * 8)
                        listRoot.loadMoreRequested()
                }

                delegate: Item {
                    id: card
                    required property var modelData
                    required property int index
                    width: itemView.width - itemView.rightMargin
                    height: cardLayout.implicitHeight + Math.round(Kirigami.Units.gridUnit * 0.55)
                    readonly property bool current: modelData.id === listRoot.currentItemId
                    // Hover is a property of the row, not of the click area: it used to be tracked
                    // by a MouseArea that excluded the icon column, so moving onto the star or the
                    // browser button killed the highlight and faded the icons away under the cursor.
                    readonly property bool hovered: cardHover.hovered
                    HoverHandler { id: cardHover }
                    readonly property bool unread: modelData.read === 0
                    readonly property var starOverride: listRoot.starOverrides[modelData.id]
                    readonly property bool starred: starOverride !== undefined
                                                    ? starOverride.value
                                                    : (listRoot.serverStars[String(modelData.id)] !== undefined
                                                       ? listRoot.serverStars[String(modelData.id)]
                                                       : modelData.starred === 1)
                    readonly property string favicon: listRoot.feedIcon(modelData.feed_id)

                    // The current row holds the focus, so a screen reader reads each row on a move.
                    focus: ListView.isCurrentItem
                    Accessible.role: Accessible.ListItem
                    Accessible.name: listRoot.rowLabel(modelData, starred)
                    Accessible.focusable: true
                    Accessible.onPressAction: listRoot.itemActivated(modelData.id)

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 1
                        radius: Kirigami.Units.smallSpacing / 2
                        color: card.current
                               ? Qt.rgba(Kirigami.Theme.highlightColor.r,
                                         Kirigami.Theme.highlightColor.g,
                                         Kirigami.Theme.highlightColor.b, 0.18)
                               : (card.hovered
                                  ? Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                            Kirigami.Theme.textColor.b, 0.07)
                                  : "transparent")
                        border.width: listRoot.keyboardUsed && itemView.activeFocus
                                      && card.index === itemView.currentIndex ? 2 : 0
                        border.color: Kirigami.Theme.focusColor
                    }

                    MouseArea {
                        id: cardArea
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        hoverEnabled: true
                        onClicked: {
                            listRoot.keyboardUsed = false
                            listRoot.itemActivated(card.modelData.id)
                        }
                    }

                    RowLayout {
                        id: cardLayout
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: Kirigami.Units.smallSpacing
                        spacing: Kirigami.Units.smallSpacing

                        Rectangle {
                            Layout.alignment: Qt.AlignTop
                            Layout.topMargin: Kirigami.Units.smallSpacing * 1.4
                            implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.42)
                            implicitHeight: implicitWidth
                            radius: implicitWidth / 2
                            color: Kirigami.Theme.highlightColor
                            opacity: card.unread ? 1 : 0
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Math.round(Kirigami.Units.gridUnit * 0.2)

                            Text {
                                Layout.fillWidth: true
                                text: card.modelData.title
                                color: card.unread ? Kirigami.Theme.textColor
                                                   : Kirigami.Theme.disabledTextColor
                                font.bold: card.unread
                                font.pixelSize:
                                    Math.round(Kirigami.Units.gridUnit * 0.82 * listRoot.textScale)
                                lineHeight: 1.15
                                lineHeightMode: Text.ProportionalHeight
                                wrapMode: Text.WordWrap
                                // Narrow widget: one line, so title, source, author and date keep
                                // the row without the summary pushing them around.
                                maximumLineCount: card.width > Kirigami.Units.gridUnit * 24 ? 2 : 1
                                elide: Text.ElideRight
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Math.round(Kirigami.Units.smallSpacing * 0.6)

                                // Cached icon first; a theme glyph covers a missing file and an
                                // SVG that QtSvg refuses to parse, so the row never shows a gap.
                                Image {
                                    id: faviconImage
                                    visible: status === Image.Ready
                                    source: card.favicon
                                    sourceSize.width: Math.round(Kirigami.Units.gridUnit * 0.8)
                                    sourceSize.height: Math.round(Kirigami.Units.gridUnit * 0.8)
                                    Layout.preferredWidth: Math.round(Kirigami.Units.gridUnit * 0.8)
                                    Layout.preferredHeight: Math.round(Kirigami.Units.gridUnit * 0.8)
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                }
                                Kirigami.Icon {
                                    visible: faviconImage.status !== Image.Ready
                                    source: "application-rss+xml"
                                    opacity: 0.6
                                    implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.8)
                                    implicitHeight: implicitWidth
                                    Layout.preferredWidth: implicitWidth
                                    Layout.preferredHeight: implicitHeight
                                }

                                // Source, author and date are three separate fields: the date keeps
                                // its width, the author gives way, and the source gives way first.
                                // One joined string used to elide the author and the date away.
                                Text {
                                    Layout.fillWidth: true
                                    text: card.modelData.feed_title || ""
                                    color: Kirigami.Theme.disabledTextColor
                                    font.pixelSize:
                                        Math.round(Kirigami.Units.gridUnit * 0.62 * listRoot.textScale)
                                    elide: Text.ElideRight
                                }
                                Text {
                                    visible: !!card.modelData.author
                                    text: "·"
                                    color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                                   Kirigami.Theme.textColor.b, 0.35)
                                    font.pixelSize:
                                        Math.round(Kirigami.Units.gridUnit * 0.62 * listRoot.textScale)
                                }
                                Text {
                                    Layout.maximumWidth: Math.round(card.width * 0.42)
                                    visible: !!card.modelData.author
                                    text: card.modelData.author || ""
                                    color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                                   Kirigami.Theme.textColor.b, 0.78)
                                    font.pixelSize:
                                        Math.round(Kirigami.Units.gridUnit * 0.66 * listRoot.textScale)
                                    elide: Text.ElideRight
                                }
                                Text {
                                    text: "·"
                                    color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                                   Kirigami.Theme.textColor.b, 0.35)
                                    font.pixelSize:
                                        Math.round(Kirigami.Units.gridUnit * 0.62 * listRoot.textScale)
                                }
                                Text {
                                    // No fillWidth and no elide: the date never loses its space.
                                    text: Api.relativeTime(card.modelData.published)
                                    color: Kirigami.Theme.disabledTextColor
                                    font.pixelSize:
                                        Math.round(Kirigami.Units.gridUnit * 0.62 * listRoot.textScale)
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                visible: text.length > 0 && card.width > Kirigami.Units.gridUnit * 20
                                text: card.modelData.summary || ""
                                color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                               Kirigami.Theme.textColor.b, 0.7)
                                font.pixelSize:
                                    Math.round(Kirigami.Units.gridUnit * 0.72 * listRoot.textScale)
                                lineHeight: 1.2
                                lineHeightMode: Text.ProportionalHeight
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }
                        }

                        Rectangle {
                            visible: card.modelData.thumb === true
                            Layout.alignment: Qt.AlignTop
                            implicitWidth: Kirigami.Units.iconSizes.large
                            implicitHeight: Kirigami.Units.iconSizes.large
                            radius: Kirigami.Units.smallSpacing / 2
                            color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                           Kirigami.Theme.textColor.b, 0.08)
                            clip: true
                            Image {
                                anchors.fill: parent
                                asynchronous: true
                                cache: true
                                fillMode: Image.PreserveAspectCrop
                                source: card.modelData.thumb === true
                                        ? listRoot.thumbBase + card.modelData.id : ""
                            }
                        }

                        ColumnLayout {
                            Layout.alignment: Qt.AlignTop
                            spacing: 0
                            PlasmaComponents3.ToolButton {
                                text: card.starred ? i18n("Remove star") : i18n("Add star")
                                focusPolicy: Qt.NoFocus
                                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                padding: 0
                                opacity: card.starred || card.hovered ? 1 : 0.65
                                onClicked: listRoot.starToggled(card.modelData.id, card.starred)

                                // A text glyph, not a themed icon: the icon theme on this machine
                                // is `freedesktop`, where `rating` and `rating-unrated` resolve to
                                // the same glyph and ignore colour, and the accent here is a pale
                                // lavender that disappears next to the text. Filled vs hollow plus
                                // a saturated gold reads in every theme.
                                contentItem: Text {
                                    text: card.starred ? "\u2605" : "\u2606"
                                    // Theme accent, darkened only when it is too light to read on
                                    // the list background. Hollow star stays plain text colour.
                                    color: card.starred
                                           ? listRoot.starAccent
                                           : Qt.rgba(Kirigami.Theme.textColor.r,
                                                     Kirigami.Theme.textColor.g,
                                                     Kirigami.Theme.textColor.b, 0.55)
                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.95)
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                }
                                PlasmaComponents3.ToolTip { text: parent.text }
                            }
                            PlasmaComponents3.ToolButton {
                                text: i18n("Open in browser")
                                icon.name: "internet-services"
                                display: AbstractButton.IconOnly
                                focusPolicy: Qt.NoFocus
                                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                opacity: card.hovered ? 1 : 0
                                onClicked: Qt.openUrlExternally(card.modelData.url)
                                PlasmaComponents3.ToolTip { text: parent.text }
                            }
                        }
                    }

                }
            }

            ColumnLayout {
                anchors.centerIn: parent
                width: parent.width * 0.8
                visible: listRoot.items.length === 0
                         && (!listRoot.loading || listRoot.initialLoadingVisible)
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents3.BusyIndicator {
                    // KDE style: the indicator sits where the content will appear, not on a modal
                    // overlay, and it covers the two waits that can take a moment on this pane.
                    Layout.alignment: Qt.AlignHCenter
                    readonly property bool waiting: (listRoot.initialLoadingVisible
                                                     && listRoot.items.length === 0)
                                                    || (!listRoot.backendUp
                                                        && listRoot.backendRetrying)
                    visible: waiting
                    running: visible
                    implicitWidth: Kirigami.Units.iconSizes.large
                    implicitHeight: implicitWidth
                }
                Kirigami.Icon {
                    Layout.alignment: Qt.AlignHCenter
                    visible: !(listRoot.initialLoadingVisible && listRoot.items.length === 0)
                             && (listRoot.backendUp || !listRoot.backendRetrying)
                    source: !listRoot.backendUp ? "network-disconnect"
                          : "mail-unread"
                    implicitWidth: Kirigami.Units.iconSizes.huge
                    implicitHeight: Kirigami.Units.iconSizes.huge
                    opacity: 0.4
                    color: Kirigami.Theme.textColor
                }
                Text {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    color: Kirigami.Theme.disabledTextColor
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.78)
                    text: !listRoot.backendUp
                          ? (listRoot.statusMessage || i18n("Waiting for the news backend…"))
                          : listRoot.items.length === 0 && listRoot.loading
                            ? i18n("Loading articles…")
                          : listRoot.searchText ? i18n("No matches for “%1”.", listRoot.searchText)
                          : listRoot.view === "starred" ? i18n("Nothing starred yet.")
                          : listRoot.view === "all" ? i18n("No articles yet. Press refresh.")
                          : i18n("You are all caught up.")
                }
            }

            PlasmaComponents3.BusyIndicator {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Kirigami.Units.smallSpacing
                visible: listRoot.loading && listRoot.items.length > 0
                running: visible
                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                implicitHeight: implicitWidth
            }
        }
    }
}
