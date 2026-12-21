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
    // A window wide enough for the sidebar lists the sources there, so the title is no menu.
    property bool sidebarShown: false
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
    // The theme's selection colour, unchanged: the colour scheme decides how the list looks.
    readonly property color starAccent: Kirigami.Theme.highlightColor
    // The list is shown in a window already, so it offers no button to open one.
    property bool windowed: false
    // In a window the rows sit in a centred column of this width, larger and with quiet colours.
    property real pageColumn: Kirigami.Units.gridUnit * 42
    // The header buttons, in order. Refresh drops its label in a narrow list.
    readonly property list<Kirigami.Action> headerActionList: [
        Kirigami.Action {
            text: i18n("Refresh")
            icon.name: "view-refresh"
            tooltip: i18n("Refresh feeds (R)")
            enabled: !listRoot.refreshRunning
            onTriggered: listRoot.refreshRequested()
        },
        Kirigami.Action {
            text: i18n("Mark All as Read")
            icon.name: "mail-mark-read"
            tooltip: i18n("Mark everything here read (Shift+A)")
            enabled: listRoot.total > 0
            onTriggered: listRoot.markAllRequested()
        },
        Kirigami.Action {
            text: i18n("Add Feed…")
            icon.name: "list-add"
            tooltip: i18n("Add a feed (Ctrl+N)")
            onTriggered: listRoot.addFeedRequested()
        },
        Kirigami.Action {
            text: i18n("Open in Window")
            icon.name: "window-new"
            tooltip: i18n("Open News Curator in its own window")
            visible: !listRoot.windowed
            onTriggered: listRoot.windowRequested()
        },
        Kirigami.Action {
            text: i18n("Configure News Curator…")
            icon.name: "configure"
            tooltip: i18n("Settings (Ctrl+,)")
            onTriggered: listRoot.settingsRequested()
        }
    ]
    readonly property real pageInset: windowed ? Math.max(0, (width - pageColumn) / 2) : 0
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

    // The source button asks MainView for the sources drawer; the wide layout shows the same
    // list as a sidebar.
    function openSources() {
        sourcesRequested()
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
    readonly property bool searchShown: searchField.text.length > 0 || searchField.activeFocus
    readonly property bool searchFocused: searchField.activeFocus

    function takeFocus() {
        itemView.forceActiveFocus()
    }

    function openSearch() {
        searchField.forceActiveFocus()
    }

    function closeSearch() {
        searchField.text = ""
        takeFocus()
    }

    function rowLabel(item, starred) {
        var parts = [item.title]
        if (item.read === 0)
            parts.push(i18n("unread"))
        if (starred)
            parts.push(i18n("starred"))
        if ((item.progress | 0) > 0 && (item.progress | 0) < 100)
            parts.push(i18n("%1 percent read", item.progress | 0))
        if (item.feed_title)
            parts.push(item.feed_title)
        if (item.author)
            parts.push(item.author)
        if (item.published > 0)
            parts.push(Api.longDate(item.published))
        return parts.join(", ")
    }

    // Right-click menu of a row, filled in for the row that asked.
    property var menuRow: null
    property bool menuRowStarred: false
    function openRowMenu(row, starred) {
        menuRow = row
        menuRowStarred = starred
        rowMenu.popup()
    }

    PlasmaComponents3.Menu {
        id: rowMenu
        PlasmaComponents3.MenuItem {
            text: listRoot.menuRow && listRoot.menuRow.read === 0 ? i18n("Mark as Read")
                                                                    : i18n("Mark as Unread")
            icon.name: "mail-mark-read"
            onTriggered: listRoot.readToggled(listRoot.menuRow.id, listRoot.menuRow.read === 1)
        }
        PlasmaComponents3.MenuItem {
            text: listRoot.menuRowStarred ? i18n("Remove Star") : i18n("Add Star")
            icon.name: "rating"
            onTriggered: listRoot.starToggled(listRoot.menuRow.id, listRoot.menuRowStarred)
        }
        PlasmaComponents3.MenuSeparator {}
        PlasmaComponents3.MenuItem {
            text: i18n("Open in Browser")
            icon.name: "internet-services"
            enabled: !!listRoot.menuRow && !!listRoot.menuRow.url
            onTriggered: Qt.openUrlExternally(listRoot.menuRow.url)
        }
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
    signal sourcesRequested()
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

        // Header: back to the sources and the actions, the title with its count, the search field.
        ColumnLayout {
            id: header
            Layout.fillWidth: true
            Layout.margins: Kirigami.Units.smallSpacing
            Layout.leftMargin: Kirigami.Units.smallSpacing + listRoot.pageInset
            Layout.rightMargin: Kirigami.Units.smallSpacing + listRoot.pageInset
            spacing: Kirigami.Units.smallSpacing

            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                // Back to the Sources page, as Mail's "‹ Mailboxes".
                PlasmaComponents3.ToolButton {
                    id: sourceButton
                    objectName: "source-button"
                    visible: !listRoot.sidebarShown
                    text: i18n("Sources")
                    icon.name: "go-previous"
                    display: AbstractButton.TextBesideIcon
                    Accessible.description: i18n("Choose what to show")
                    onClicked: listRoot.openSources()
                    PlasmaComponents3.ToolTip { text: i18n("Choose what to show") }
                }

                PlasmaComponents3.BusyIndicator {
                    visible: listRoot.loading || listRoot.spinnerLoading || listRoot.refreshRunning
                    running: visible
                    implicitWidth: Kirigami.Units.iconSizes.smallMedium
                    implicitHeight: implicitWidth
                }

                // Every action is a button: a menu for the one or two left over hid Settings.
                Item { Layout.fillWidth: true }
                Repeater {
                    model: listRoot.headerActionList.filter((a) => a.visible)
                    delegate: PlasmaComponents3.ToolButton {
                        required property var modelData
                        required property int index
                        text: modelData.text
                        icon.name: modelData.icon.name
                        enabled: modelData.enabled
                        display: index === 0 && listRoot.width >= Kirigami.Units.gridUnit * 22
                                 ? AbstractButton.TextBesideIcon : AbstractButton.IconOnly
                        onClicked: modelData.trigger()
                        PlasmaComponents3.ToolTip { text: modelData.tooltip || modelData.text }
                    }
                }
            }

            // The source as a large title with its count, as Mail titles a mailbox.
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Kirigami.Units.smallSpacing
                spacing: Kirigami.Units.smallSpacing
                PlasmaComponents3.Label {
                    id: titleLabel
                    Layout.fillWidth: true
                    text: listRoot.selectionTitle
                    font.weight: Font.Bold
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * (listRoot.windowed ? 1.8 : 1.35))
                    elide: Text.ElideRight
                    Accessible.role: Accessible.Heading
                }
                PlasmaComponents3.Label {
                    visible: listRoot.total > 0
                    text: listRoot.total
                    opacity: 0.6
                    Accessible.name: i18np("%1 article", "%1 articles", listRoot.total)
                }
            }

            Kirigami.SearchField {
                id: searchField
                Layout.fillWidth: true
                text: listRoot.searchText
                // The view already waits before it asks the backend.
                delaySearch: false
                onTextChanged: listRoot.searchChanged(text)
                Accessible.name: i18n("Search articles")
                onAccepted: listRoot.takeFocus()
                Keys.onDownPressed: listRoot.takeFocus()
            }
        }

        Kirigami.Separator { Layout.fillWidth: true }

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
                rightMargin: listRoot.pageInset > Kirigami.Units.gridUnit ? 0
                             : Kirigami.Units.smallSpacing + Kirigami.Units.gridUnit * 0.6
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
                    height: cardLayout.implicitHeight + pad * 2
                    readonly property real pad: Math.round(Kirigami.Units.gridUnit * (listRoot.windowed ? 1 : 0.55))
                    // Left column that holds the unread dot; the text and the separator start after it.
                    readonly property real gutter: Math.round(Kirigami.Units.gridUnit * 1.15) + listRoot.pageInset
                    readonly property bool current: modelData.id === listRoot.currentItemId
                    // Hover belongs to the row, not to the click area, so the star keeps it.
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
                    // Started but not finished: shown as a bar and a percentage in the source line.
                    readonly property int progress: modelData.progress | 0
                    readonly property bool inProgress: progress > 0 && progress < 100
                    readonly property real scale_: listRoot.textScale

                    // The current row holds the focus, so a screen reader reads each row on a move.
                    focus: ListView.isCurrentItem
                    Accessible.role: Accessible.ListItem
                    Accessible.name: listRoot.rowLabel(modelData, starred)
                    Accessible.focusable: true
                    Accessible.onPressAction: listRoot.itemActivated(modelData.id)

                    // Breeze list item: solid selection in the theme highlight with the matching text
                    // colour, a light tint of it under the pointer, no separators.
                    readonly property bool filled: current && !listRoot.windowed
                    readonly property color fg: filled ? Kirigami.Theme.highlightedTextColor
                                                        : Kirigami.Theme.textColor
                    readonly property color fgDim: Qt.rgba(fg.r, fg.g, fg.b, 0.65)

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: Math.round(Kirigami.Units.smallSpacing / 2)
                        anchors.leftMargin: Kirigami.Units.smallSpacing + listRoot.pageInset
                        anchors.rightMargin: Math.round(Kirigami.Units.smallSpacing / 2) + listRoot.pageInset
                        radius: Kirigami.Units.cornerRadius
                        color: card.filled
                               ? Kirigami.Theme.highlightColor
                               : (card.hovered || card.current
                                  ? Qt.rgba(Kirigami.Theme.highlightColor.r, Kirigami.Theme.highlightColor.g,
                                            Kirigami.Theme.highlightColor.b, 0.25)
                                  : "transparent")
                        border.width: listRoot.keyboardUsed && itemView.activeFocus
                                      && card.index === itemView.currentIndex ? 2 : 0
                        border.color: Kirigami.Theme.focusColor
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onClicked: (mouse) => {
                            if (mouse.button === Qt.RightButton) {
                                listRoot.openRowMenu(card.modelData, card.starred)
                                return
                            }
                            listRoot.keyboardUsed = false
                            listRoot.itemActivated(card.modelData.id)
                        }
                    }

                    Rectangle {
                        x: listRoot.pageInset + Math.round((card.gutter - listRoot.pageInset - width) / 2) + Kirigami.Units.smallSpacing / 2
                        y: card.pad + Math.round(titleText.font.pixelSize * 0.45)
                        width: Math.round(Kirigami.Units.gridUnit * 0.5)
                        height: width
                        radius: width / 2
                        color: card.filled ? Kirigami.Theme.highlightedTextColor
                                            : Kirigami.Theme.highlightColor
                        visible: card.unread
                    }

                    RowLayout {
                        id: cardLayout
                        x: card.gutter
                        y: card.pad
                        width: card.width - card.gutter - listRoot.pageInset - Kirigami.Units.smallSpacing * 2
                        spacing: Kirigami.Units.smallSpacing * 2

                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignTop
                            spacing: Math.round(Kirigami.Units.gridUnit * 0.15)

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing

                                Text {
                                    id: titleText
                                    Layout.fillWidth: true
                                    Layout.alignment: Qt.AlignTop
                                    text: card.modelData.title
                                    color: card.fg
                                    font.weight: card.unread ? Font.Bold : Font.Normal
                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * (listRoot.windowed ? 1.05 : 0.82) * card.scale_)
                                    lineHeight: 1.12
                                    lineHeightMode: Text.ProportionalHeight
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                }
                                Kirigami.Icon {
                                    Layout.alignment: Qt.AlignTop
                                    visible: card.starred
                                    source: "rating"
                                    implicitWidth: Kirigami.Units.iconSizes.small
                                    implicitHeight: implicitWidth
                                }
                                Text {
                                    Layout.alignment: Qt.AlignTop
                                    Layout.topMargin: Math.round(Kirigami.Units.gridUnit * 0.08)
                                    text: Api.relativeTime(card.modelData.published)
                                    color: card.fgDim
                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.66 * card.scale_)
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Math.round(Kirigami.Units.smallSpacing * 0.8)

                                // Cached icon first; a theme glyph covers a missing or unreadable one.
                                Image {
                                    id: faviconImage
                                    visible: status === Image.Ready
                                    source: card.favicon
                                    sourceSize.width: Math.round(Kirigami.Units.gridUnit * 0.75)
                                    sourceSize.height: Math.round(Kirigami.Units.gridUnit * 0.75)
                                    Layout.preferredWidth: Math.round(Kirigami.Units.gridUnit * 0.75)
                                    Layout.preferredHeight: Math.round(Kirigami.Units.gridUnit * 0.75)
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                }
                                Kirigami.Icon {
                                    visible: faviconImage.status !== Image.Ready
                                    source: "application-rss+xml"
                                    opacity: 0.55
                                    implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.75)
                                    implicitHeight: implicitWidth
                                    Layout.preferredWidth: implicitWidth
                                    Layout.preferredHeight: implicitHeight
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: card.modelData.author
                                          ? (card.modelData.feed_title || "") + "  ·  " + card.modelData.author
                                          : (card.modelData.feed_title || "")
                                    color: card.fgDim
                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.68 * card.scale_)
                                    elide: Text.ElideRight
                                }
                                // Reading progress: a short track with the share read, then the number.
                                Rectangle {
                                    visible: card.inProgress
                                    Layout.alignment: Qt.AlignVCenter
                                    implicitWidth: Math.round(Kirigami.Units.gridUnit * 1.6)
                                    implicitHeight: Math.max(3, Math.round(Kirigami.Units.gridUnit * 0.2))
                                    radius: height / 2
                                    color: Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.18)
                                    Rectangle {
                                        width: parent.width * card.progress / 100
                                        height: parent.height
                                        radius: parent.radius
                                        color: card.filled ? Kirigami.Theme.highlightedTextColor
                                                            : Kirigami.Theme.highlightColor
                                    }
                                }
                                Text {
                                    visible: card.inProgress
                                    text: i18n("%1%", card.progress)
                                    color: card.fgDim
                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.66 * card.scale_)
                                    font.features: { "tnum": 1 }
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.topMargin: Math.round(Kirigami.Units.gridUnit * 0.1)
                                visible: text.length > 0
                                text: (card.modelData.summary || "").replace(/\s+/g, " ").trim()
                                color: card.fgDim
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * (listRoot.windowed ? 0.82 : 0.72) * card.scale_)
                                lineHeight: 1.18
                                lineHeightMode: Text.ProportionalHeight
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }
                        }

                        Rectangle {
                            visible: card.modelData.thumb === true
                            Layout.alignment: Qt.AlignTop
                            implicitWidth: Math.round(Kirigami.Units.gridUnit * 3.2)
                            implicitHeight: implicitWidth
                            radius: Kirigami.Units.smallSpacing * 1.5
                            color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                           Kirigami.Theme.textColor.b, 0.06)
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
                    }

                    // One page of text needs a line between articles; the popup rows do without.
                    Kirigami.Separator {
                        visible: listRoot.windowed
                        x: card.gutter
                        width: cardLayout.width
                        anchors.bottom: parent.bottom
                        opacity: 0.6
                    }

                    // Inline action under the pointer, as Kirigami list delegates show theirs.
                    PlasmaComponents3.ToolButton {
                        anchors.right: parent.right
                        anchors.rightMargin: Kirigami.Units.smallSpacing + listRoot.pageInset
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: Kirigami.Units.smallSpacing
                        text: card.starred ? i18n("Remove star") : i18n("Add star")
                        icon.name: card.starred ? "rating" : "rating-unrated"
                        display: AbstractButton.IconOnly
                        focusPolicy: Qt.NoFocus
                        visible: card.hovered
                        onClicked: listRoot.starToggled(card.modelData.id, card.starred)
                        PlasmaComponents3.ToolTip { text: parent.text }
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
                // Kirigami placeholder: heading, one line, and an action when one helps.
                Kirigami.PlaceholderMessage {
                    Layout.fillWidth: true
                    visible: !(listRoot.initialLoadingVisible && listRoot.items.length === 0)
                             && (listRoot.backendUp || !listRoot.backendRetrying)
                    icon.name: !listRoot.backendUp ? "network-disconnect"
                             : listRoot.searchText ? "edit-find"
                             : listRoot.view === "starred" ? "rating"
                             : "mail-read"
                    text: !listRoot.backendUp ? i18n("Waiting for the Backend")
                        : listRoot.items.length === 0 && listRoot.loading ? i18n("Loading Articles")
                        : listRoot.searchText ? i18n("No Results")
                        : listRoot.feeds.length === 0 ? i18n("No Feeds Yet")
                        : listRoot.view === "starred" ? i18n("No Starred Articles")
                        : listRoot.view === "all" ? i18n("No Articles")
                        : i18n("All Caught Up")
                    explanation: !listRoot.backendUp
                                 ? (listRoot.statusMessage || i18n("News Curator starts it on its own."))
                               : listRoot.searchText ? i18n("Nothing matches “%1”.", listRoot.searchText)
                               : listRoot.feeds.length === 0 ? i18n("Follow a site to see its articles here.")
                               : listRoot.view === "starred" ? i18n("Star an article to keep it here.")
                               : listRoot.view === "all" ? i18n("Refresh to fetch new articles.")
                               : i18n("There are no unread articles here.")
                    helpfulAction: Kirigami.Action {
                        enabled: listRoot.backendUp && listRoot.feeds.length === 0
                        text: i18n("Add Feed…")
                        icon.name: "list-add"
                        onTriggered: listRoot.addFeedRequested()
                    }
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
