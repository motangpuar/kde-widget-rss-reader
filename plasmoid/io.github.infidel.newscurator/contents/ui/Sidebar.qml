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

    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                       Kirigami.Theme.textColor.b, 0.035)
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
        model: sidebar.rows()
        currentIndex: {
            for (var i = 0; model && i < model.length; ++i) {
                if (sidebar.isSelected(model[i]))
                    return i
            }
            return 0
        }
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
        Accessible.role: Accessible.List
        Accessible.name: i18n("Sources")

        Keys.onPressed: (event) => {
            if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
                return
            if (event.key === Qt.Key_Down)
                sidebar.choose(model[sidebar.step(currentIndex, 1)])
            else if (event.key === Qt.Key_Up)
                sidebar.choose(model[sidebar.step(currentIndex, -1)])
            else
                return
            event.accepted = true
        }

        delegate: Item {
            id: row
            required property var modelData
            required property int index
            readonly property bool heading: modelData.kind === "heading"
            readonly property bool selected: sidebar.isSelected(modelData)
            width: ListView.view.width
            height: heading ? Math.round(Kirigami.Units.gridUnit * 1.7)
                            : Math.round(Kirigami.Units.gridUnit * 1.55)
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
                anchors.leftMargin: Kirigami.Units.gridUnit * 0.75
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Kirigami.Units.smallSpacing
                text: row.modelData.label || ""
                color: Kirigami.Theme.disabledTextColor
                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.64)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }

            Rectangle {
                visible: !row.heading
                anchors.fill: parent
                anchors.leftMargin: Kirigami.Units.smallSpacing * 2
                anchors.rightMargin: Kirigami.Units.smallSpacing * 2
                radius: Kirigami.Units.smallSpacing * 1.5
                color: row.selected
                       ? Qt.rgba(sidebar.accent.r, sidebar.accent.g, sidebar.accent.b, 0.18)
                       : (rowHover.hovered ? Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                                     Kirigami.Theme.textColor.b, 0.06)
                                           : "transparent")
                border.width: row.selected && sourceList.activeFocus ? 2 : 0
                border.color: Kirigami.Theme.focusColor
            }
            HoverHandler { id: rowHover; enabled: !row.heading }
            TapHandler { enabled: !row.heading; onTapped: sidebar.choose(row.modelData) }

            RowLayout {
                visible: !row.heading
                anchors.fill: parent
                anchors.leftMargin: Kirigami.Units.gridUnit * 0.75
                anchors.rightMargin: Kirigami.Units.gridUnit * 0.75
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
                    color: row.modelData.kind === "view" ? sidebar.accent : Kirigami.Theme.textColor
                    isMask: row.modelData.kind === "view"
                    implicitWidth: Kirigami.Units.iconSizes.small
                    implicitHeight: implicitWidth
                    Layout.preferredWidth: implicitWidth
                    Layout.preferredHeight: implicitHeight
                }
                Text {
                    Layout.fillWidth: true
                    text: row.modelData.label || ""
                    color: Kirigami.Theme.textColor
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                    font.weight: row.selected ? Font.DemiBold : Font.Normal
                    elide: Text.ElideRight
                }
                Text {
                    visible: (row.modelData.count || 0) > 0
                    text: row.modelData.count || ""
                    color: Kirigami.Theme.disabledTextColor
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.68)
                }
            }
        }
    }
}
