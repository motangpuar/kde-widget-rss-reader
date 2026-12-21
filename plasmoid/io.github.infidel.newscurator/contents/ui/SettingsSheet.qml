import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Dialogs
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.plasma5support as P5Support
import "Api.js" as Api

Item {
    id: sheet

    property var prefs: ({})
    property var feeds: []
    property bool backendUp: false
    property string exportDir: ""
    // Backend connection, mirrored from KConfig by main.qml.
    property bool updateCheckEnabled: true
    property string installedVersion: ""
    property string updateVersion: ""
    property string skippedVersion: ""
    property bool updateChecking: false
    property bool iconsRunning: false
    property int iconsDone: 0
    property int iconsTotal: 0
    property string connectionMode: "socket"
    property int backendPort: 8770
    property string socketPath: ""
    property string backendEndpoint: ""

    Accessible.role: Accessible.Dialog
    Accessible.name: i18n("Settings")

    // Tab reaches controls below the fold, so the page follows the focus.
    readonly property Item focusedItem: Window.activeFocusItem
    onFocusedItemChanged: {
        var page = scroll.contentItem
        var item = focusedItem
        while (item && item !== page.contentItem)
            item = item.parent
        if (!visible || !item)
            return
        var top = focusedItem.mapToItem(page.contentItem, 0, 0).y
        var margin = Kirigami.Units.gridUnit
        if (top - margin < page.contentY)
            scrollTo(top - margin)
        else if (top + focusedItem.height + margin > page.contentY + page.height)
            scrollTo(top + focusedItem.height + margin - page.height)
    }

    function scrollTo(y) {
        var page = scroll.contentItem
        page.contentY = Math.max(0, Math.min(page.contentHeight - page.height, y))
    }

    Keys.onPressed: (event) => {
        var page = scroll.contentItem
        if (event.key === Qt.Key_PageDown)
            scrollTo(page.contentY + page.height * 0.9)
        else if (event.key === Qt.Key_PageUp)
            scrollTo(page.contentY - page.height * 0.9)
        else
            return
        event.accepted = true
    }

    signal closed()
    signal backendSettingsChanged(string mode, int port, string path)
    // "restart" | "stop": the widget owns the daemon's lifetime, so the sheet only asks.
    signal backendActionRequested(string action)
    signal prefChanged(string key, var value)
    signal prefsPatched(var values)
    signal refreshNowRequested()
    signal updateCheckToggled(bool enabled)
    signal updateCheckRequested()
    signal updateDetailsRequested()
    signal iconsRefreshRequested()
    signal updateSkipCleared()
    signal importOpml(string text)
    signal feedsAdded(int added, int failed)
    signal subscriptionsChanged()
    signal addFeedRequested(string folder)
    signal deleteFeedRequested(int id)

    property string opmlStatus: ""
    readonly property bool pickerOpen: opmlDialog.visible || exportDialog.visible
    property string exportStatus: ""
    property string feedStatus: ""
    property bool feedStatusIsError: false

    // Bulk address validation: check every pasted line before adding anything.
    property var checkResults: []
    property bool checking: false
    property bool adding: false

    // Inline feed editor: 0 = no row is being edited.
    property int editingId: 0

    readonly property int gutter: Kirigami.Units.gridUnit

    // Plasma's default checkmark is drawn from the desktop theme and does not always show a
    // visible change here, so the indicator is drawn with two Breeze symbolic icons instead: the
    // box is always visible and the checkmark appears while the box is ticked.
    // A setting that is on or off is a switch at the end of its row, as in System Settings.
    component ToggleBox: RowLayout {
        id: box
        property alias text: label.text
        property alias checked: toggle.checked
        signal toggled()
        Layout.fillWidth: true
        spacing: Kirigami.Units.smallSpacing
        Text {
            id: label
            Layout.fillWidth: true
            color: Kirigami.Theme.textColor
            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.8)
            wrapMode: Text.WordWrap
        }
        PlasmaComponents3.Switch {
            id: toggle
            Accessible.name: label.text
            onToggled: box.toggled()
        }
    }


    // ---------------------------------------------------------------- helpers
    function pref(key, fallback) {
        var value = prefs ? prefs[key] : undefined
        return value === undefined || value === null ? fallback : value
    }

    // Folder picker entries: "no folder" first, then every folder currently in use.
    function folderNames() {
        var names = []
        for (var i = 0; i < (feeds ? feeds.length : 0); ++i) {
            var name = feeds[i].folder || ""
            if (name.length > 0 && names.indexOf(name) < 0)
                names.push(name)
        }
        names.sort()
        return names
    }

    function setFolder(feed, folder) {
        var target = String(folder || "")
        feedStatus = i18n("Moving %1…", feedLabel(feed))
        feedStatusIsError = false
        Api.request("POST", "/api/feeds/update", { "id": feed.id, "folder": target },
                    function (status, data) {
            if (status !== 200 || !data || data.error) {
                sheet.feedStatus = (data && data.error) ? data.error
                                                        : i18n("Could not move that feed.")
                sheet.feedStatusIsError = true
                return
            }
            sheet.feedStatus = target.length > 0
                    ? i18n("Moved %1 to %2", feedLabel(feed), target)
                    : i18n("Moved %1 out of its folder", feedLabel(feed))
            sheet.feedStatusIsError = false
            sheet.subscriptionsChanged()
        })
    }

    function favicon(feed) {
        return (feed && feed.icon) ? feed.icon : ""
    }

    function feedLabel(feed) {
        return (feed && (feed.title || feed.url)) || ""
    }

    // Feeds grouped by folder, with the ungrouped bucket last so real folders read first.
    function buildGroups() {
        var order = []
        var buckets = ({})
        for (var i = 0; i < (feeds ? feeds.length : 0); ++i) {
            var feed = feeds[i]
            var key = feed.folder || ""
            if (!buckets[key]) {
                buckets[key] = []
                order.push(key)
            }
            buckets[key].push(feed)
        }
        order.sort(function (a, b) {
            if (a === "")
                return 1
            if (b === "")
                return -1
            return a.localeCompare(b)
        })
        var groups = []
        for (var k = 0; k < order.length; ++k) {
            var name = order[k]
            groups.push({
                "name": name,
                "label": name.length > 0 ? name : i18n("No folder"),
                "items": buckets[name],
                "count": buckets[name].length
            })
        }
        return groups
    }

    property var feedGroups: buildGroups()

    onVisibleChanged: {
        if (visible) {
            closeButton.forceActiveFocus()
        } else {
            editingId = 0
            feedStatus = ""
        }
    }

    function addressLines() {
        var raw = urlsArea.text.split(/[\s,]+/)
        var out = []
        for (var i = 0; i < raw.length; ++i) {
            var text = raw[i].trim()
            if (text.length > 0 && out.indexOf(text) < 0)
                out.push(text)
        }
        return out.slice(0, 50)
    }

    function checkAddresses() {
        var lines = addressLines()
        if (lines.length === 0) {
            exportStatus = i18n("Paste one feed address per line first.")
            return
        }
        checking = true
        checkResults = []
        exportStatus = i18n("Checking %1 addresses…", lines.length)
        Api.request("POST", "/api/validate", { "urls": lines }, function (status, data) {
            sheet.checking = false
            if (status !== 200 || !data) {
                sheet.exportStatus = i18n("Could not check those addresses.")
                return
            }
            sheet.checkResults = data.results || []
            var good = sheet.checkResults.filter(function (r) { return r.ok }).length
            var dupes = sheet.checkResults.filter(function (r) { return r.existing }).length
            sheet.exportStatus = i18n("%1 of %2 addresses are usable feeds", good,
                                      sheet.checkResults.length)
                                  + (dupes > 0 ? i18n(" (%1 already followed)", dupes) : "")
        })
    }

    function followChecked() {
        var urls = checkResults.filter(function (r) { return r.ok && !r.existing })
                                  .map(function (r) { return r.url })
        if (urls.length === 0) {
            exportStatus = i18n("Nothing to add: check the addresses first.")
            return
        }
        adding = true
        exportStatus = i18n("Following %1 feeds…", urls.length)
        Api.request("POST", "/api/feeds/bulk",
                    { "urls": urls, "folder": listFolder.text.trim() },
                    function (status, data) {
            sheet.adding = false
            if (status !== 200 || !data) {
                sheet.exportStatus = i18n("Could not add those feeds.")
                return
            }
            var failed = (data.results || []).filter(function (r) { return !r.ok }).length
            sheet.exportStatus = failed === 0
                    ? (data.added === 1 ? i18n("Added 1 feed.") : i18n("Added %1 feeds.", data.added))
                    : i18n("Added %1, %2 failed.", data.added, failed)
            urlsArea.text = ""
            sheet.checkResults = []
            sheet.feedsAdded(data.added, failed)
        })
    }

    function saveFeed(id, title, url, folder) {
        feedStatus = i18n("Saving…")
        feedStatusIsError = false
        Api.request("POST", "/api/feeds/update",
                    { "id": id, "title": title, "url": url, "folder": folder },
                    function (status, data) {
            if (status !== 200 || !data || data.error) {
                sheet.feedStatus = (data && data.error) ? data.error
                                                        : i18n("Could not save that feed.")
                sheet.feedStatusIsError = true
                return
            }
            sheet.editingId = 0
            sheet.feedStatus = i18n("Saved %1", (data.feed && (data.feed.title || data.feed.url)) || "")
            sheet.feedStatusIsError = false
            sheet.subscriptionsChanged()
        })
    }

    function setEnabled(feed, enabled) {
        feedStatus = i18n("Saving…")
        feedStatusIsError = false
        Api.request("POST", "/api/feeds/update", { "id": feed.id, "enabled": enabled ? 1 : 0 },
                    function (status, data) {
            if (status !== 200 || !data || data.error) {
                sheet.feedStatus = (data && data.error) ? data.error
                                                        : i18n("Could not update that feed.")
                sheet.feedStatusIsError = true
                return
            }
            sheet.feedStatus = enabled ? i18n("Resumed %1", feed.title || feed.url)
                                       : i18n("Paused %1", feed.title || feed.url)
            sheet.feedStatusIsError = false
            sheet.subscriptionsChanged()
        })
    }

    function exportToFile(url) {
        var path = url.toString().replace(/^file:\/\//, "")
        exportStatus = i18n("Writing %1…", path)
        Api.request("POST", "/api/opml/save", { "path": path }, function (status, data) {
            if (status === 200 && data) {
                sheet.exportStatus = i18n("Saved %1 feeds to %2", data.feeds, data.path)
                if (data.fallback)
                    sheet.exportStatus += " " + i18n("(that folder is not writable, so the "
                                                     + "export went to the app data folder)")
            } else {
                sheet.exportStatus = (data && data.error) ? data.error
                                                          : i18n("Could not write that file.")
            }
        })
    }

    FileDialog {
        id: opmlDialog
        title: i18n("Import OPML")
        fileMode: FileDialog.OpenFile
        nameFilters: [i18n("OPML exports (*.opml *.xml)"), i18n("All files (*)")]
        onAccepted: loadOpmlFile(selectedFile)
    }

    P5Support.DataSource {
        id: exec
        engine: "executable"
        connectedSources: []
        onNewData: (source, data) => {
            disconnectSource(source)
            if (data["exit code"] !== 0) {
                sheet.spinnerRequested(false)
                sheet.opmlStatus = i18n("Could not read file: %1", data["stderr"] || "unknown error")
                return
            }
            var text = data["stdout"] || ""
            if (text.indexOf("<opml") < 0) {
                sheet.spinnerRequested(false)
                sheet.opmlStatus = i18n("That file is not an OPML export.")
                return
            }
            sheet.opmlStatus = i18n("Importing OPML...")
            //showNotice(i18n("Importing OPML..."))
            sheet.importOpml(text)
        }
    }
    
    signal spinnerRequested(bool on)

    function loadOpmlFile(url) {
        spinnerRequested(true)
        var path = decodeURIComponent(url.toString().replace(/^file:\/\//, ""))
        sheet.opmlStatus = i18n("Reading %1", path)
        exec.connectSource("cat '" + path.replace(/'/g, "'\\''") + "'")
    }

    FileDialog {
        id: exportDialog
        title: i18n("Save OPML export")
        fileMode: FileDialog.SaveFile
        defaultSuffix: "opml"
        acceptLabel: i18n("Save")
        nameFilters: [i18n("OPML exports (*.opml)")]
        onAccepted: sheet.exportToFile(selectedFile)
    }

    // ------------------------------------------------------------ section shell
    // One rounded card per topic so the start and the end of every section is visible.
    // One group per topic, as in iOS and macOS Settings: the name above a rounded card, the
    // explanation under it in small grey text.
    component Section: ColumnLayout {
        id: section
        property string title: ""
        property string summary: ""
        default property alias body: sectionColumn.data

        Accessible.role: Accessible.Grouping
        Accessible.name: title
        Layout.fillWidth: true
        spacing: Kirigami.Units.smallSpacing

        Text {
            Layout.leftMargin: Kirigami.Units.gridUnit * 0.6
            text: section.title
            color: Kirigami.Theme.disabledTextColor
            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.68)
            font.weight: Font.DemiBold
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: sectionColumn.implicitHeight + Kirigami.Units.gridUnit * 1.1
            radius: Kirigami.Units.smallSpacing * 2.5
            color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                           Kirigami.Theme.textColor.b, 0.045)

            ColumnLayout {
                id: sectionColumn
                anchors.fill: parent
                anchors.leftMargin: Kirigami.Units.gridUnit * 0.75
                anchors.rightMargin: Kirigami.Units.gridUnit * 0.6
                anchors.topMargin: Kirigami.Units.gridUnit * 0.55
                anchors.bottomMargin: Kirigami.Units.gridUnit * 0.55
                spacing: Kirigami.Units.smallSpacing * 1.5
            }
        }
        Text {
            Layout.fillWidth: true
            Layout.leftMargin: Kirigami.Units.gridUnit * 0.6
            Layout.rightMargin: Kirigami.Units.gridUnit * 0.6
            visible: section.summary.length > 0
            text: section.summary.charAt(0).toUpperCase() + section.summary.slice(1) + "."
            color: Kirigami.Theme.disabledTextColor
            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.64)
            wrapMode: Text.WordWrap
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "black"
        opacity: 0.4
        MouseArea {
            anchors.fill: parent
            onClicked: sheet.closed()
        }
    }

    // In a narrow popup Settings takes the whole pane, like a pushed page; in a window it is a
    // centred sheet with a shadow instead of a frame.
    readonly property bool fullPane: width < Kirigami.Units.gridUnit * 30

    Kirigami.ShadowedRectangle {
        id: card
        anchors.centerIn: parent
        width: sheet.fullPane ? parent.width : Math.min(parent.width - sheet.gutter * 2, sheet.gutter * 34)
        height: sheet.fullPane ? parent.height : Math.min(parent.height - sheet.gutter * 2, sheet.gutter * 42)
        radius: sheet.fullPane ? 0 : Kirigami.Units.smallSpacing * 3
        color: Kirigami.Theme.backgroundColor
        shadow.size: sheet.fullPane ? 0 : Kirigami.Units.gridUnit * 1.5
        shadow.yOffset: 4
        shadow.color: Qt.rgba(0, 0, 0, 0.3)
        clip: true

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: sheet.gutter * 0.75
            spacing: Kirigami.Units.smallSpacing

            // Title in the middle, Done at the trailing edge, as every Apple sheet does.
            Item {
                Layout.fillWidth: true
                implicitHeight: closeButton.implicitHeight
                Text {
                    anchors.centerIn: parent
                    text: i18n("Settings")
                    color: Kirigami.Theme.textColor
                    font.weight: Font.Bold
                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.9)
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }
                PlasmaComponents3.ToolButton {
                    id: closeButton
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: i18n("Done")
                    onClicked: sheet.closed()
                    contentItem: Text {
                        text: closeButton.text
                        color: {
                            var c = Kirigami.Theme.highlightColor
                            var f = Kirigami.Theme.textColor
                            var light = (0.2126 * f.r + 0.7152 * f.g + 0.0722 * f.b) < 0.5
                            return light ? Qt.darker(c, 1.9) : Qt.lighter(c, 1.55)
                        }
                        font.weight: Font.DemiBold
                        font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.8)
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                    }
                }
            }

            PlasmaComponents3.ScrollView {
                id: scroll
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                ScrollBar.vertical.policy: ScrollBar.AsNeeded
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                contentWidth: availableWidth

                ColumnLayout {
                    width: scroll.availableWidth
                    spacing: Kirigami.Units.smallSpacing * 2

                    // ------------------------------------------------------ reading
                    Section {
                        title: i18n("Reading")
                        summary: i18n("what happens when you open an article")

                        // First row of the card on purpose: the list is where the widget is
                        // actually used, so its text size is the setting people look for. The
                        // reader has its own control in its toolbar.
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing

                            Text {
                                Layout.fillWidth: true
                                text: i18n("Text size in the list")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.8)
                                elide: Text.ElideRight
                            }
                            PlasmaComponents3.ToolButton {
                                text: i18n("Smaller text")
                                icon.name: "format-font-size-less"
                                display: AbstractButton.IconOnly
                                enabled: sheet.pref("list_scale", 100) > 80
                                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                onClicked: sheet.prefChanged("list_scale",
                                    Math.max(80, sheet.pref("list_scale", 100) - 10))
                                PlasmaComponents3.ToolTip { text: parent.text }
                            }
                            Text {
                                text: i18n("%1%", sheet.pref("list_scale", 100))
                                color: Kirigami.Theme.textColor
                                horizontalAlignment: Text.AlignRight
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.8)
                                Layout.preferredWidth: Math.round(Kirigami.Units.gridUnit * 1.8)
                            }
                            PlasmaComponents3.ToolButton {
                                text: i18n("Bigger text")
                                icon.name: "format-font-size-more"
                                display: AbstractButton.IconOnly
                                enabled: sheet.pref("list_scale", 100) < 160
                                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                onClicked: sheet.prefChanged("list_scale",
                                    Math.min(160, sheet.pref("list_scale", 100) + 10))
                                PlasmaComponents3.ToolTip { text: parent.text }
                            }
                        }
                        ToggleBox {
                            text: i18n("Mark read when opened")
                            checked: sheet.pref("auto_mark_read", 1) === 1
                            onToggled: sheet.prefChanged("auto_mark_read", checked ? 1 : 0)
                        }
                        ToggleBox {
                            text: i18n("Open articles in the system browser instead")
                            checked: sheet.pref("open_external", 0) === 1
                            onToggled: sheet.prefChanged("open_external", checked ? 1 : 0)
                        }

                    }

                    // -------------------------------------------------------- feeds
                    Section {
                        title: i18n("Feeds")
                        summary: i18n("%1 subscriptions", sheet.feeds.length)

                        Repeater {
                            model: sheet.feedGroups
                            delegate: ColumnLayout {
                                id: group
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing / 2

                                RowLayout {
                                      id: headerRow
                                          Layout.fillWidth: true
                                          Layout.topMargin: Kirigami.Units.smallSpacing / 2
                                          spacing: Kirigami.Units.smallSpacing
                                          Kirigami.Icon {
                                              source: "folder"
                                              implicitWidth: Kirigami.Units.iconSizes.small
                                              implicitHeight: Kirigami.Units.iconSizes.small
                                              opacity: 0.7
                                      }
                                      Text {
                                          text: group.modelData.label
                                          color: Kirigami.Theme.textColor
                                          font.bold: true
                                          font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.74)
                                      }
                                      Text {
                                          text: group.modelData.count
                                          color: Kirigami.Theme.disabledTextColor
                                          font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.7)
                                      }
                                      Item { Layout.fillWidth: true }
                                      PlasmaComponents3.ToolButton {
                                          text: group.modelData.name.length > 0
                                                ? i18n("Add a feed to %1", group.modelData.name)
                                                : i18n("Add a feed without a folder")
                                          icon.name: "list-add"
                                          display: AbstractButton.IconOnly
                                          enabled: sheet.backendUp
                                          onClicked: sheet.addFeedRequested(group.modelData.name)
                                          PlasmaComponents3.ToolTip { text: parent.text }
                                      }
                                }

                                Repeater {
                                    model: group.modelData.items
                                    delegate: ColumnLayout {
                                        id: feedCard
                                        required property var modelData
                                        Layout.fillWidth: true
                                        spacing: Kirigami.Units.smallSpacing / 2

                                        readonly property bool editing: sheet.editingId === modelData.id
                                        readonly property bool hasIcon: sheet.favicon(modelData).length > 0
                                        property bool confirmDelete: false

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Kirigami.Units.smallSpacing

                                            Image {
                                                id: feedIcon
                                                source: sheet.favicon(feedCard.modelData)
                                                visible: status === Image.Ready
                                                sourceSize.width: Kirigami.Units.iconSizes.small
                                                sourceSize.height: Kirigami.Units.iconSizes.small
                                                Layout.alignment: Qt.AlignVCenter
                                            }
                                            Kirigami.Icon {
                                                visible: !(feedCard.hasIcon
                                                           && feedIcon.status === Image.Ready)
                                                source: "application-rss+xml"
                                                implicitWidth: Kirigami.Units.iconSizes.small
                                                implicitHeight: Kirigami.Units.iconSizes.small
                                                opacity: 0.8
                                            }

                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 0
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: sheet.feedLabel(feedCard.modelData)
                                                    color: feedCard.modelData.last_error
                                                           ? Kirigami.Theme.negativeTextColor
                                                           : (feedCard.modelData.enabled
                                                              ? Kirigami.Theme.textColor
                                                              : Kirigami.Theme.disabledTextColor)
                                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.74)
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: feedCard.modelData.enabled
                                                          ? feedCard.modelData.url
                                                          : i18n("Paused · %1", feedCard.modelData.url)
                                                    color: Kirigami.Theme.disabledTextColor
                                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.66)
                                                    elide: Text.ElideMiddle
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    visible: !!feedCard.modelData.last_error
                                                    text: feedCard.modelData.last_error || ""
                                                    color: Kirigami.Theme.negativeTextColor
                                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.64)
                                                    elide: Text.ElideRight
                                                }
                                            }

                                            PlasmaComponents3.ToolButton {
                                                id: feedActions
                                                text: i18n("Actions for %1", sheet.feedLabel(feedCard.modelData))
                                                icon.name: "overflow-menu"
                                                display: AbstractButton.IconOnly
                                                enabled: sheet.backendUp
                                                onClicked: feedMenu.popup(feedActions,
                                                    feedActions.width - feedMenu.implicitWidth,
                                                    feedActions.height)
                                                PlasmaComponents3.ToolTip { text: i18n("Edit, pause, move or delete") }

                                                PlasmaComponents3.Menu {
                                                    id: feedMenu
                                                    PlasmaComponents3.MenuItem {
                                                        text: feedCard.editing ? i18n("Stop Editing") : i18n("Edit…")
                                                        icon.name: "document-edit"
                                                        onTriggered: sheet.editingId = feedCard.editing
                                                                     ? 0 : feedCard.modelData.id
                                                    }
                                                    PlasmaComponents3.MenuItem {
                                                        text: feedCard.modelData.enabled ? i18n("Pause")
                                                                                         : i18n("Resume")
                                                        icon.name: feedCard.modelData.enabled
                                                                   ? "media-playback-pause" : "media-playback-start"
                                                        onTriggered: sheet.setEnabled(feedCard.modelData,
                                                                                      !feedCard.modelData.enabled)
                                                    }
                                                    PlasmaComponents3.Menu {
                                                        title: i18n("Move to Folder")
                                                        icon.name: "folder"
                                                        PlasmaComponents3.MenuItem {
                                                            text: i18n("No Folder")
                                                            font.bold: (feedCard.modelData.folder || "") === ""
                                                            onTriggered: sheet.setFolder(feedCard.modelData, "")
                                                        }
                                                        Repeater {
                                                            model: sheet.folderNames()
                                                            delegate: PlasmaComponents3.MenuItem {
                                                                required property var modelData
                                                                text: String(modelData)
                                                                font.bold: feedCard.modelData.folder === String(modelData)
                                                                onTriggered: sheet.setFolder(feedCard.modelData,
                                                                                             String(modelData))
                                                            }
                                                        }
                                                        PlasmaComponents3.MenuSeparator {}
                                                        PlasmaComponents3.MenuItem {
                                                            text: i18n("New Folder…")
                                                            onTriggered: sheet.editingId = feedCard.modelData.id
                                                        }
                                                    }
                                                    PlasmaComponents3.MenuSeparator {}
                                                    PlasmaComponents3.MenuItem {
                                                        text: i18n("Delete…")
                                                        icon.name: "edit-delete"
                                                        onTriggered: feedCard.confirmDelete = true
                                                    }
                                                }
                                            }
                                        }

                                        // Deleting asks once, in place, with the destructive button last.
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.leftMargin: Kirigami.Units.gridUnit * 1.4
                                            visible: feedCard.confirmDelete
                                            spacing: Kirigami.Units.smallSpacing
                                            Text {
                                                Layout.fillWidth: true
                                                text: i18n("Delete this feed and its articles?")
                                                color: Kirigami.Theme.textColor
                                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                                                wrapMode: Text.WordWrap
                                            }
                                            PlasmaComponents3.Button {
                                                text: i18n("Cancel")
                                                onClicked: feedCard.confirmDelete = false
                                            }
                                            PlasmaComponents3.Button {
                                                text: i18n("Delete")
                                                icon.name: "edit-delete"
                                                onClicked: {
                                                    feedCard.confirmDelete = false
                                                    sheet.deleteFeedRequested(feedCard.modelData.id)
                                                }
                                            }
                                        }

                                        GridLayout {
                                            Layout.fillWidth: true
                                            Layout.leftMargin: Kirigami.Units.gridUnit * 1.4
                                            visible: feedCard.editing
                                            columns: 3
                                            columnSpacing: Kirigami.Units.smallSpacing
                                            rowSpacing: Kirigami.Units.smallSpacing / 2

                                            PlasmaComponents3.TextField {
                                                id: editTitle
                                                Layout.fillWidth: true
                                                Layout.columnSpan: 2
                                                Accessible.name: i18n("Title")
                                                placeholderText: i18n("Title")
                                                text: feedCard.modelData.title || ""
                                            }
                                            PlasmaComponents3.TextField {
                                                id: editFolder
                                                Layout.fillWidth: true
                                                Accessible.name: i18n("Folder")
                                                placeholderText: i18n("Folder")
                                                text: feedCard.modelData.folder || ""
                                            }
                                            PlasmaComponents3.TextField {
                                                id: editUrl
                                                Layout.fillWidth: true
                                                Layout.columnSpan: 3
                                                Accessible.name: i18n("Feed address")
                                                placeholderText: i18n("Feed address")
                                                text: feedCard.modelData.url || ""
                                            }
                                            RowLayout {
                                                Layout.columnSpan: 3
                                                Layout.fillWidth: true
                                                spacing: Kirigami.Units.smallSpacing
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: i18n("Changing the address re-checks it before saving.")
                                                    color: Kirigami.Theme.disabledTextColor
                                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.66)
                                                    wrapMode: Text.WordWrap
                                                }
                                                PlasmaComponents3.Button {
                                                    text: i18n("Save")
                                                    icon.name: "document-save"
                                                    onClicked: sheet.saveFeed(feedCard.modelData.id,
                                                                              editTitle.text.trim(),
                                                                              editUrl.text.trim(),
                                                                              editFolder.text.trim())
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: sheet.feedStatus.length > 0
                            text: sheet.feedStatus
                            color: sheet.feedStatusIsError ? Kirigami.Theme.negativeTextColor
                                                           : Kirigami.Theme.disabledTextColor
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.7)
                            wrapMode: Text.WordWrap
                        }
                    }

                    // ---------------------------------------------------- add feeds
                    Section {
                        title: i18n("Add feeds")
                        summary: i18n("check addresses before following")

                        PlasmaComponents3.TextArea {
                            id: urlsArea
                            Accessible.name: i18n("Feed addresses, one per line")
                            // A text area types a tab by default, which traps keyboard users here.
                            Keys.onTabPressed: nextItemInFocusChain(true).forceActiveFocus(Qt.TabFocusReason)
                            Keys.onBacktabPressed: nextItemInFocusChain(false).forceActiveFocus(Qt.BacktabFocusReason)
                            Layout.fillWidth: true
                            Layout.minimumHeight: Kirigami.Units.gridUnit * 4.5
                            placeholderText: "lwn.net/headlines/rss\nhttps://arstechnica.com/feed/\nexample.substack.com"
                            wrapMode: TextEdit.Wrap
                            background: Rectangle {
                                //color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                //               Kirigami.Theme.textColor.b, 0.06)
                                border.width: 1
                                border.color: Qt.rgba(Kirigami.Theme.textColor.r,
                                                      Kirigami.Theme.textColor.g,
                                                      Kirigami.Theme.textColor.b, 0.2)
                                radius: Kirigami.Units.smallSpacing / 2
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            PlasmaComponents3.TextField {
                                id: listFolder
                                Layout.fillWidth: true
                                Accessible.name: i18n("Folder for the new feeds (optional)")
                                placeholderText: i18n("Folder for the new feeds (optional)")
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Check addresses")
                                icon.name: "dialog-ok-apply"
                                enabled: !sheet.checking && !sheet.adding && urlsArea.text.length > 0
                                onClicked: sheet.checkAddresses()
                            }
                            PlasmaComponents3.BusyIndicator {
                                visible: sheet.checking || sheet.adding
                                running: sheet.checking || sheet.adding
                                implicitWidth: Kirigami.Units.gridUnit * 1.4
                                implicitHeight: Kirigami.Units.gridUnit * 1.4
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: sheet.exportStatus.length > 0
                            text: sheet.exportStatus
                            color: Kirigami.Theme.disabledTextColor
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.7)
                            wrapMode: Text.WordWrap
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            visible: sheet.checkResults.length > 0

                            Repeater {
                                model: sheet.checkResults
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: Kirigami.Units.smallSpacing

                                    Kirigami.Icon {
                                        source: modelData.ok ? "dialog-ok-apply" : "dialog-error"
                                        color: modelData.ok ? Kirigami.Theme.positiveTextColor
                                                            : Kirigami.Theme.negativeTextColor
                                        implicitWidth: Kirigami.Units.iconSizes.small
                                        implicitHeight: Kirigami.Units.iconSizes.small
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: modelData.ok
                                              ? (modelData.title || modelData.url)
                                                + " · " + i18n("%1 items", modelData.entries)
                                                + (modelData.existing ? " · " + i18n("already followed") : "")
                                              : modelData.url + " · " + (modelData.error || i18n("failed"))
                                        color: modelData.ok ? Kirigami.Theme.textColor
                                                            : Kirigami.Theme.negativeTextColor
                                        font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.7)
                                        elide: Text.ElideRight
                                    }
                                }
                            }

                            PlasmaComponents3.Button {
                                Layout.topMargin: Kirigami.Units.smallSpacing
                                text: i18n("Follow checked feeds")
                                icon.name: "list-add"
                                enabled: !sheet.adding
                                         && sheet.checkResults.filter(function (r) {
                                                return r.ok && !r.existing
                                            }).length > 0
                                onClicked: sheet.followChecked()
                            }
                        }

                        // Import from Opml Row 
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: 1
                            Layout.topMargin: Kirigami.Units.smallSpacing
                            color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                           Kirigami.Theme.textColor.b, 0.1)
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            Text {
                                Layout.fillWidth: true
                                text: i18n("Import From File")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }

                            PlasmaComponents3.Button {
                                text: i18n("From OPML file…")
                                icon.name: "document-import"
                                onClicked: opmlDialog.open()
                            }
                            Item { Layout.fillWidth: true }
                        }

                        // Export Feeds to OPML Row 
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            Text {
                                Layout.fillWidth: true
                                text: i18n("Export Feed to File")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Save OPML file…")
                                icon.name: "document-save-as"
                                onClicked: {
                                    if (sheet.exportDir.length > 0)
                                        exportDialog.currentFolder = "file://" + sheet.exportDir
                                    exportDialog.open()
                                }
                            }
                            Item { Layout.fillWidth: true }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: sheet.opmlStatus.length > 0
                            text: sheet.opmlStatus
                            color: Kirigami.Theme.disabledTextColor
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.7)
                            wrapMode: Text.WordWrap
                        }
                    }

                    // ------------------------------------------------------ backend
                    Section {
                        title: i18n("Backend")
                        summary: i18n("local service on this machine")

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            Rectangle {
                                implicitWidth: Kirigami.Units.smallSpacing * 1.6
                                implicitHeight: implicitWidth
                                radius: implicitWidth / 2
                                color: sheet.backendUp ? Kirigami.Theme.positiveTextColor
                                                       : Kirigami.Theme.negativeTextColor
                            }
                            Text {
                                Layout.fillWidth: true
                                text: sheet.backendUp ? i18n("Connected")
                                                      : i18n("Offline — start the knewsd service")
                                color: sheet.backendUp ? Kirigami.Theme.textColor
                                                       : Kirigami.Theme.negativeTextColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.74)
                                elide: Text.ElideRight
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Refresh now")
                                icon.name: "view-refresh"
                                enabled: sheet.backendUp
                                onClicked: sheet.refreshNowRequested()
                            }
                        }

                        // Connection: the same daemon can serve a loopback port or a unix
                        // socket. QML has no unix-socket transport, so socket mode publishes an
                        // ephemeral loopback port for this widget (endpoint.json).
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            Text {
                                text: i18n("Connection")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                            Item { Layout.fillWidth: true }
                            PlasmaComponents3.ComboBox {
                                Layout.preferredWidth: Kirigami.Units.gridUnit * 11
                                Accessible.name: i18n("Connection")
                                model: [i18n("Local HTTP port"), i18n("Unix socket")]
                                currentIndex: sheet.connectionMode === "socket" ? 1 : 0
                                onActivated: (index) => {
                                    sheet.backendSettingsChanged(index === 1 ? "socket" : "port",
                                                                 sheet.backendPort,
                                                                 sheet.socketPath)
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            visible: sheet.connectionMode !== "socket"
                            Text {
                                text: i18n("Port")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                            Item { Layout.fillWidth: true }
                            PlasmaComponents3.TextField {
                                Layout.preferredWidth: Kirigami.Units.gridUnit * 5.5
                                Accessible.name: i18n("Port")
                                text: String(sheet.backendPort)
                                horizontalAlignment: TextInput.AlignRight
                                validator: IntValidator { bottom: 1024; top: 65535 }
                                onEditingFinished: {
                                    var value = parseInt(text, 10)
                                    if (!isNaN(value) && value >= 1024 && value <= 65535
                                            && value !== sheet.backendPort)
                                        sheet.backendSettingsChanged("port", value, sheet.socketPath)
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            visible: sheet.connectionMode === "socket"
                            Text {
                                text: i18n("Socket path")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                            PlasmaComponents3.TextField {
                                Layout.fillWidth: true
                                Accessible.name: i18n("Socket path")
                                text: sheet.socketPath
                                placeholderText: i18n("default: $XDG_RUNTIME_DIR/knews-curator/knewsd.sock")
                                onEditingFinished: {
                                    if (text !== sheet.socketPath)
                                        sheet.backendSettingsChanged("socket",
                                                                     sheet.backendPort,
                                                                     text.trim())
                                }
                            }
                        }

                        // Actions live here so a GUI-only install never needs a terminal.
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            PlasmaComponents3.Button {
                                text: i18n("Restart backend")
                                icon.name: "view-refresh"
                                onClicked: sheet.backendActionRequested("restart")
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Stop backend")
                                icon.name: "process-stop"
                                onClicked: sheet.backendActionRequested("stop")
                            }
                            Item { Layout.fillWidth: true }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            PlasmaComponents3.BusyIndicator {
                                visible: sheet.iconsRunning
                                running: visible
                                implicitWidth: Kirigami.Units.gridUnit * 1.3
                                implicitHeight: implicitWidth
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Refresh source icons")
                                icon.name: "image-x-generic"
                                enabled: sheet.backendUp && !sheet.iconsRunning
                                onClicked: sheet.iconsRefreshRequested()
                            }
                            Text {
                                Layout.fillWidth: true
                                text: sheet.iconsRunning
                                      ? i18n("Redownloading icons… %1 of %2",
                                             sheet.iconsDone, sheet.iconsTotal)
                                      : i18n("Fixes a wrong or missing favicon in the list.")
                                color: Kirigami.Theme.disabledTextColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.68)
                                wrapMode: Text.WordWrap
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: sheet.backendEndpoint
                            visible: sheet.backendEndpoint.length > 0
                            color: Kirigami.Theme.disabledTextColor
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.68)
                            elide: Text.ElideMiddle
                        }

                        Text {
                            Layout.fillWidth: true
                            text: i18n("Feeds refresh in the background every %1 minutes; "
                                       + "this list lives on this machine only.",
                                       Math.round(sheet.pref("refresh_minutes", 30)))
                            color: Kirigami.Theme.disabledTextColor
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.68)
                            wrapMode: Text.WordWrap
                        }
                    }

                    // ------------------------------------------------------ keyboard
                    Section {
                        title: i18n("Keyboard")

                        Repeater {
                            model: [
                                [i18n("Up, Down or K, J"), i18n("move in the list")],
                                [i18n("Enter"), i18n("open the article")],
                                [i18n("Right, Left or J, K"), i18n("next or previous article, in the reader")],
                                [i18n("Space, Shift+Space"), i18n("scroll a page, in the reader")],
                                [i18n("+ and -"), i18n("text size, in the reader")],
                                [i18n("S"), i18n("star")],
                                [i18n("M"), i18n("mark read or unread, in the list")],
                                [i18n("B"), i18n("open in the browser")],
                                [i18n("/ or Ctrl+F"), i18n("search")],
                                [i18n("R or F5"), i18n("refresh")],
                                [i18n("Shift+A"), i18n("mark everything here read")],
                                [i18n("Ctrl+Z"), i18n("undo it, while the notice shows")],
                                [i18n("Ctrl+N"), i18n("add a feed")],
                                [i18n("Ctrl+,"), i18n("settings")],
                                [i18n("Esc"), i18n("go back or close")]
                            ]
                            delegate: RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
                                Text {
                                    Layout.preferredWidth: Kirigami.Units.gridUnit * 9
                                    text: modelData[0]
                                    color: Kirigami.Theme.textColor
                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: modelData[1]
                                    color: Kirigami.Theme.disabledTextColor
                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }

                    // ------------------------------------------------------- updates
                    // KCM form conventions: label on the left, control on the right, descriptions in
                    // disabled colour underneath. A boolean is a Switch, not a checkbox in a row of
                    // buttons, so the state is readable without reading the text twice.
                    Section {
                        title: i18n("Updates")
                        summary: i18n("checks daily, installs nothing")

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            Text {
                                Layout.fillWidth: true
                                text: i18n("Check for new versions")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                            PlasmaComponents3.Switch {
                                Accessible.name: i18n("Check for new versions")
                                checked: sheet.updateCheckEnabled
                                enabled: true
                                onToggled: sheet.updateCheckToggled(checked)
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: i18n("One request per day to GitHub. The widget never downloads "
                                       + "or installs anything — it links to the release page.")
                            color: Kirigami.Theme.disabledTextColor
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.68)
                            wrapMode: Text.WordWrap
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Kirigami.Units.smallSpacing
                            Text {
                                Layout.fillWidth: true
                                text: i18n("Installed version")
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                            Text {
                                text: sheet.installedVersion
                                color: Kirigami.Theme.disabledTextColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            visible: sheet.updateVersion.length > 0
                            spacing: Kirigami.Units.smallSpacing
                            Kirigami.Icon {
                                source: "cloud-download"
                                implicitWidth: Math.round(Kirigami.Units.gridUnit * 0.85)
                                implicitHeight: implicitWidth
                            }
                            Text {
                                Layout.fillWidth: true
                                text: i18n("Version %1 is available", sheet.updateVersion)
                                color: Kirigami.Theme.textColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.76)
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Details…")
                                onClicked: sheet.updateDetailsRequested()
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            visible: sheet.skippedVersion.length > 0
                            spacing: Kirigami.Units.smallSpacing
                            Text {
                                Layout.fillWidth: true
                                text: i18n("Skipping version %1", sheet.skippedVersion)
                                color: Kirigami.Theme.disabledTextColor
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.72)
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Reset")
                                onClicked: sheet.updateSkipCleared()
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Item { Layout.fillWidth: true }
                            PlasmaComponents3.BusyIndicator {
                                visible: sheet.updateChecking
                                running: visible
                                implicitWidth: Kirigami.Units.gridUnit * 1.3
                                implicitHeight: implicitWidth
                            }
                            PlasmaComponents3.Button {
                                text: i18n("Check now")
                                icon.name: "view-refresh"
                                enabled: sheet.updateCheckEnabled && !sheet.updateChecking
                                onClicked: sheet.updateCheckRequested()
                            }
                        }
                    }
                }
            }
        }
    }
}
