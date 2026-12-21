import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3

// Source list for a wide window, after the Mail sidebar: the three views, then each folder with its
// feeds, then the feeds outside a folder. Counts are unread items. Choosing a row changes the list.
FocusScope {
    id: sidebar

    property var feeds: []
    property var folders: []
    property var counts: ({})
    property string view: "unread"
    property int selectedFeedId: 0
    property string selectedFolder: ""
    property var iconFor: null
    property color accent: Kirigami.Theme.highlightColor
    // Text typed in the drawer's filter field; empty shows every source.
    property string filter: ""
    // The sidebar follows the arrow keys at once. The drawer only moves the highlight and waits
    // for Enter, so browsing it does not reload the list on every step.
    property bool chooseOnMove: true
    // Grouped style, after Mail's Mailboxes page: each group is a rounded card on a grey page,
    // with an upper-case header above it, a chevron on each row and a check on the current one.
    property bool grouped: false
    // Card colour: the View colour set, read from a hidden item, since the page uses Window.
    readonly property color cardColor: viewColors.background
    Item {
        id: viewColors
        // Read here: through the id the colour stayed at its unset value, black, on some starts.
        readonly property color background: Kirigami.Theme.backgroundColor
        Kirigami.Theme.colorSet: Kirigami.Theme.View
        Kirigami.Theme.inherit: false
    }
    readonly property alias currentIndex: sourceList.currentIndex

    onViewChanged: sourceList.currentIndex = sourceList.selectedIndex()
    onSelectedFeedIdChanged: sourceList.currentIndex = sourceList.selectedIndex()
    onSelectedFolderChanged: sourceList.currentIndex = sourceList.selectedIndex()

    function focusList() {
        sourceList.forceActiveFocus()
    }

    signal sourceSelected(string kind, string value)

    function rows() {
        var counts = sidebar.counts || {}
        var out = [
            { "kind": "view", "value": "unread", "label": i18n("Unread"), "icon": "mail-unread",
              "count": counts.unread || 0 },
            { "kind": "view", "value": "starred", "label": i18n("Starred"), "icon": "rating",
              "count": counts.starred || 0 },
            { "kind": "view", "value": "all", "label": i18n("All Items"), "icon": "view-list-details",
              "count": 0 }
        ]
        for (var i = 0; i < folders.length; ++i) {
            var name = String(folders[i])
            var inFolder = feeds.filter(function (f) { return f.folder === name })
            var unread = inFolder.reduce(function (n, f) { return n + (f.unread || 0) }, 0)
            out.push({ "kind": "heading", "label": name })
            out.push({ "kind": "folder", "value": name, "label": i18n("All in %1", name),
                       "icon": "folder", "count": unread })
            for (var j = 0; j < inFolder.length; ++j)
                out.push(feedRow(inFolder[j]))
        }
        var loose = feeds.filter(function (f) { return !f.folder })
        if (loose.length > 0) {
            out.push({ "kind": "heading", "label": i18n("Feeds") })
            for (var k = 0; k < loose.length; ++k)
                out.push(feedRow(loose[k]))
        }
        return out
    }

    // Keep the rows whose label contains the filter; a heading stays only above a kept row.
    function filtered(all) {
        var needle = filter.trim().toLowerCase()
        if (!needle)
            return all
        var out = []
        var heading = null
        for (var i = 0; i < all.length; ++i) {
            var row = all[i]
            if (row.kind === "heading") {
                heading = row
                continue
            }
            if (String(row.label).toLowerCase().indexOf(needle) < 0)
                continue
            if (heading) {
                out.push(heading)
                heading = null
            }
            out.push(row)
        }
        return out
    }

    function feedRow(feed) {
        return { "kind": "feed", "value": String(feed.id), "label": feed.title || feed.url,
                 "icon": "", "image": iconFor ? (iconFor(feed.id) || "") : "",
                 "count": feed.unread || 0 }
    }

    function isSelected(row) {
        if (row.kind === "feed")
            return selectedFeedId === Number(row.value)
        if (row.kind === "folder")
            return selectedFeedId <= 0 && selectedFolder === row.value
        if (row.kind === "view")
            return selectedFeedId <= 0 && selectedFolder.length === 0 && view === row.value
        return false
    }

    function choose(row) {
        if (row && row.kind !== "heading")
            sourceSelected(row.kind, row.value)
    }

    // The source rows skip headings when moved through with the keys.
    function step(from, delta) {
        var model = sourceList.model
        for (var i = from + delta; i >= 0 && i < model.length; i += delta) {
            if (model[i].kind !== "heading")
                return i
        }
        return from
    }

    // KDE sidebars use the Window colour set, as Dolphin's places panel does.
    Kirigami.Theme.colorSet: Kirigami.Theme.Window
    Kirigami.Theme.inherit: false
    Rectangle {
        anchors.fill: parent
        color: Kirigami.Theme.backgroundColor
    }

    ListView {
        id: sourceList
        anchors.fill: parent
        anchors.topMargin: Kirigami.Units.smallSpacing * 2
        clip: true
        focus: true
        activeFocusOnTab: true
        keyNavigationEnabled: false
        boundsBehavior: Flickable.StopAtBounds
        model: sidebar.filtered(sidebar.rows())
        // The selected source, or the first row a filter leaves.
        function selectedIndex() {
            for (var i = 0; model && i < model.length; ++i) {
                if (sidebar.isSelected(model[i]))
                    return i
            }
            return sidebar.step(-1, 1)
        }
        // Set, not bound: the drawer moves it ahead of the source until Enter.
        Component.onCompleted: currentIndex = selectedIndex()
        onModelChanged: currentIndex = selectedIndex()
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
        Accessible.role: Accessible.List
        Accessible.name: i18n("Sources")

        Keys.onPressed: (event) => {
            if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
                return
            if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                var next = sidebar.step(currentIndex, event.key === Qt.Key_Down ? 1 : -1)
                currentIndex = next
                if (sidebar.chooseOnMove)
                    sidebar.choose(model[next])
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                       || event.key === Qt.Key_Space) {
                sidebar.choose(model[currentIndex])
            } else {
                return
            }
            event.accepted = true
        }

        delegate: Item {
            id: row
            required property var modelData
            required property int index
            readonly property bool heading: modelData.kind === "heading"
            readonly property bool selected: sidebar.isSelected(modelData)
            readonly property var rowsAround: ListView.view ? ListView.view.model : []
            // Ends of a card: a heading or the list edge on that side.
            readonly property bool first: index === 0 || rowsAround[index - 1].kind === "heading"
            readonly property bool last: index === rowsAround.length - 1
                                         || rowsAround[index + 1].kind === "heading"
            readonly property real inset: sidebar.grouped ? Kirigami.Units.gridUnit * 0.8 : 0
            readonly property bool keyRow: row.ListView.isCurrentItem && sourceList.activeFocus
            width: ListView.view.width
            height: heading ? Math.round(Kirigami.Units.gridUnit * (sidebar.grouped ? 2 : 1.7))
                            : Math.round(Kirigami.Units.gridUnit * (sidebar.grouped ? 2.2 : 1.55))
            focus: ListView.isCurrentItem
            Accessible.role: heading ? Accessible.Heading : Accessible.ListItem
            Accessible.name: heading ? modelData.label
                                     : (modelData.count > 0 ? i18n("%1, %2 unread", modelData.label,
                                                                   modelData.count)
                                                            : modelData.label)
            Accessible.selectable: !heading
            Accessible.selected: selected
            Accessible.onPressAction: sidebar.choose(modelData)

            Text {
                visible: row.heading
                anchors.left: parent.left
                anchors.leftMargin: sidebar.grouped ? Kirigami.Units.gridUnit * 1.6
                                                    : Kirigami.Units.gridUnit * 0.75
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Kirigami.Units.smallSpacing
                text: sidebar.grouped ? String(row.modelData.label || "").toUpperCase()
                                      : (row.modelData.label || "")
                color: Kirigami.Theme.textColor
                opacity: sidebar.grouped ? 0.55 : 0.7
                font.weight: sidebar.grouped ? Font.Normal : Font.Bold
                font.pixelSize: sidebar.grouped ? Math.round(Kirigami.Units.gridUnit * 0.62)
                                                : Kirigami.Theme.defaultFont.pixelSize
                elide: Text.ElideRight
            }

            // Grouped: one segment of the card, rounded only at its ends, an inset hairline below.
            Kirigami.ShadowedRectangle {
                visible: sidebar.grouped && !row.heading
                anchors.fill: parent
                anchors.leftMargin: row.inset
                anchors.rightMargin: row.inset
                color: rowHover.hovered ? Qt.darker(sidebar.cardColor, 1.04) : sidebar.cardColor
                corners.topLeftRadius: row.first ? Kirigami.Units.cornerRadius * 2.5 : 0
                corners.topRightRadius: row.first ? Kirigami.Units.cornerRadius * 2.5 : 0
                corners.bottomLeftRadius: row.last ? Kirigami.Units.cornerRadius * 2.5 : 0
                corners.bottomRightRadius: row.last ? Kirigami.Units.cornerRadius * 2.5 : 0
                border.width: row.keyRow ? 2 : 0
                border.color: Kirigami.Theme.focusColor
                Rectangle {
                    visible: !row.last
                    anchors.left: parent.left
                    anchors.leftMargin: Kirigami.Units.gridUnit * 2.1
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 1
                    color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                   Kirigami.Theme.textColor.b, 0.1)
                }
            }

            Rectangle {
                visible: !sidebar.grouped && !row.heading
                anchors.fill: parent
                anchors.leftMargin: Kirigami.Units.smallSpacing
                anchors.rightMargin: Kirigami.Units.smallSpacing
                radius: Kirigami.Units.cornerRadius
                color: row.selected
                       ? Kirigami.Theme.highlightColor
                       : (rowHover.hovered ? Qt.rgba(Kirigami.Theme.highlightColor.r, Kirigami.Theme.highlightColor.g,
                                                     Kirigami.Theme.highlightColor.b, 0.25)
                                           : "transparent")
                // The focus ring marks the keyboard row; in the drawer it can differ from the source.
                border.width: (sidebar.chooseOnMove ? row.selected : row.ListView.isCurrentItem)
                              && sourceList.activeFocus ? 2 : 0
                border.color: Kirigami.Theme.focusColor
            }
            HoverHandler { id: rowHover; enabled: !row.heading }
            TapHandler { enabled: !row.heading; onTapped: sidebar.choose(row.modelData) }

            RowLayout {
                visible: !row.heading
                readonly property bool filled: row.selected && !sidebar.grouped
                anchors.fill: parent
                anchors.leftMargin: row.inset + Kirigami.Units.gridUnit * 0.75
                anchors.rightMargin: row.inset + Kirigami.Units.gridUnit * 0.6
                spacing: Kirigami.Units.smallSpacing * 1.5

                Image {
                    id: favicon
                    visible: (row.modelData.image || "").length > 0 && status === Image.Ready
                    source: row.modelData.image || ""
                    sourceSize.width: Kirigami.Units.iconSizes.small
                    sourceSize.height: Kirigami.Units.iconSizes.small
                    Layout.preferredWidth: Kirigami.Units.iconSizes.small
                    Layout.preferredHeight: Kirigami.Units.iconSizes.small
                    fillMode: Image.PreserveAspectFit
                }
                Kirigami.Icon {
                    visible: !favicon.visible
                    source: row.modelData.icon || "application-rss+xml"
                    color: parent.filled ? Kirigami.Theme.highlightedTextColor : Kirigami.Theme.textColor
                    isMask: parent.filled
                    implicitWidth: Kirigami.Units.iconSizes.small
                    implicitHeight: implicitWidth
                    Layout.preferredWidth: implicitWidth
                    Layout.preferredHeight: implicitHeight
                }
                Text {
                    Layout.fillWidth: true
                    text: row.modelData.label || ""
                    color: parent.filled ? Kirigami.Theme.highlightedTextColor : Kirigami.Theme.textColor
                    elide: Text.ElideRight
                }
                Text {
                    visible: (row.modelData.count || 0) > 0
                    text: row.modelData.count || ""
                    color: parent.filled ? Kirigami.Theme.highlightedTextColor : Kirigami.Theme.textColor
                    opacity: 0.7
                }
                // Grouped rows: a check on the current source, a chevron on every row.
                Kirigami.Icon {
                    visible: sidebar.grouped && row.selected
                    source: "checkmark"
                    implicitWidth: Kirigami.Units.iconSizes.small
                    implicitHeight: implicitWidth
                }
                Kirigami.Icon {
                    visible: sidebar.grouped
                    source: "go-next"
                    opacity: 0.4
                    implicitWidth: Kirigami.Units.iconSizes.small
                    implicitHeight: implicitWidth
                }
            }
        }
    }
}
