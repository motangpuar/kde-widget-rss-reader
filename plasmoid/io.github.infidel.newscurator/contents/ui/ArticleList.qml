import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3
import "Api.js" as Api

Item {
    id: listRoot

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
    // A plasmawindowed instance of this applet is running: the panel copy only supervises.
    property bool windowedActive: false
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
    signal restartRequested()
    signal windowedRequested()
    signal windowedCloseRequested()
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
                    // Compact: content width + padding, but never more than the bar can spare, so a
                    // long feed name elides instead of pushing the actions out.
                    implicitWidth: Math.min(sourceContent.implicitWidth
                                            + leftPadding + rightPadding,
                                            Math.max(Kirigami.Units.gridUnit * 8,
                                                     header.width * 0.62))
                    Layout.maximumWidth: implicitWidth
                    leftPadding: Kirigami.Units.smallSpacing
                    rightPadding: Kirigami.Units.smallSpacing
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
                        anchors.centerIn: parent
                        text: listRoot.total
                        color: Kirigami.Theme.textColor
                        opacity: 0.8
                        font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.66)
                    }
                }

                Item { Layout.fillWidth: true }

                // One icon per action, in a stable order: search, mark read, refresh, add, settings.
                PlasmaComponents3.ToolButton {
                    icon.name: "edit-find"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: {
                        listRoot.searchOpen = !listRoot.searchOpen
                        if (listRoot.searchOpen)
                            searchField.forceActiveFocus()
                    }
                    PlasmaComponents3.ToolTip { text: i18n("Search") }
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "mail-mark-read"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    enabled: listRoot.total > 0
                    onClicked: listRoot.markAllRequested()
                    PlasmaComponents3.ToolTip { text: i18n("Mark everything here read…") }
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "view-refresh"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: listRoot.refreshRequested()
                    PlasmaComponents3.ToolTip {
                        text: listRoot.refreshRunning ? i18n("Refreshing…") : i18n("Refresh feeds")
                    }
                    PlasmaComponents3.BusyIndicator {
                        anchors.centerIn: parent
                        implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.9)
                        implicitHeight: implicitWidth
                        running: listRoot.refreshRunning
                        visible: listRoot.refreshRunning
                    }
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "list-add"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: listRoot.addFeedRequested()
                    PlasmaComponents3.ToolTip { text: i18n("Add feed") }
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "window-new"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: listRoot.windowedRequested()
                    PlasmaComponents3.ToolTip {
                        text: listRoot.windowedActive ? i18n("Running in a window")
                                                      : i18n("Open in a window")
                    }
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "settings-configure"
                    display: AbstractButton.IconOnly
                    implicitHeight: parent.height
                    onClicked: listRoot.settingsRequested()
                    PlasmaComponents3.ToolTip { text: i18n("Settings") }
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
            onAccepted: listRoot.searchOpen = false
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
            readonly property bool windowed: listRoot.windowedActive
            visible: backendProblem || hasUpdate || windowed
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
                    source: statusStrip.backendProblem ? "process-stop"
                          : statusStrip.windowed ? "window-new" : "cloud-download"
                    implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.8)
                    implicitHeight: implicitWidth
                }

                Text {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    color: Kirigami.Theme.textColor
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                    text: {
                        if (statusStrip.windowed && !statusStrip.backendProblem) {
                            return i18n("Running in a window. This panel copy only supervises "
                                        + "the backend.")
                        }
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
                    visible: statusStrip.windowed && !statusStrip.backendProblem
                    icon.name: "window-close"
                    text: i18n("Close window")
                    display: AbstractButton.TextBesideIcon
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                    onClicked: listRoot.windowedCloseRequested()
                    PlasmaComponents3.ToolTip { text: i18n("Close the windowed instance") }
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
                    visible: statusStrip.hasUpdate
                    icon.name: "dialog-cancel"
                    display: AbstractButton.IconOnly
                    onClicked: listRoot.updateSkipRequested()
                    PlasmaComponents3.ToolTip { text: i18n("Skip this version") }
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: !listRoot.windowedActive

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

                onContentYChanged: {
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
                    readonly property string favicon: listRoot.feedIcon(modelData.feed_id)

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
                    }

                    MouseArea {
                        id: cardArea
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        hoverEnabled: true
                        onClicked: listRoot.itemActivated(card.modelData.id)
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
                                maximumLineCount: 2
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

                                Text {
                                    Layout.fillWidth: true
                                    text: {
                                        var parts = [card.modelData.feed_title]
                                        if (card.modelData.author)
                                            parts.push(card.modelData.author)
                                        parts.push(Api.relativeTime(card.modelData.published))
                                        return parts.filter(function (p) { return !!p }).join(" · ")
                                    }
                                    color: Kirigami.Theme.disabledTextColor
                                    font.pixelSize:
                                        Math.round(Kirigami.Units.gridUnit * 0.66 * listRoot.textScale)
                                    elide: Text.ElideRight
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
                                icon.name: card.modelData.starred === 1 ? "rating" : "rating-unrated"
                                display: AbstractButton.IconOnly
                                focusPolicy: Qt.NoFocus
                                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                opacity: card.modelData.starred === 1 || card.hovered ? 1 : 0
                                onClicked: listRoot.starToggled(card.modelData.id,
                                                                card.modelData.starred === 1)
                                PlasmaComponents3.ToolTip { text: i18n("Toggle star") }
                            }
                            PlasmaComponents3.ToolButton {
                                icon.name: "internet-services"
                                display: AbstractButton.IconOnly
                                focusPolicy: Qt.NoFocus
                                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                opacity: card.hovered ? 1 : 0
                                onClicked: Qt.openUrlExternally(card.modelData.url)
                                PlasmaComponents3.ToolTip { text: i18n("Open in browser") }
                            }
                        }
                    }

                }
            }

            ColumnLayout {
                anchors.centerIn: parent
                width: parent.width * 0.8
                visible: listRoot.windowedActive
                         || (listRoot.items.length === 0 && !listRoot.loading)
                spacing: Kirigami.Units.smallSpacing

                Kirigami.Icon {
                    Layout.alignment: Qt.AlignHCenter
                    source: !listRoot.backendUp ? "network-disconnect"
                          : listRoot.windowedActive ? "window-new" : "mail-unread"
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
                          : listRoot.windowedActive
                            ? i18n("This widget is running in a window. The panel copy keeps the "
                                   + "backend alive; close the window to read here again.")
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
                visible: listRoot.loading && listRoot.items.length > 0 && !listRoot.windowedActive
                running: visible
                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                implicitHeight: implicitWidth
            }
        }
    }
}
