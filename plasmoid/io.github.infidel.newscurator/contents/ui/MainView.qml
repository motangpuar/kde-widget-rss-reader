import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Effects
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3

// Everything the user sees: list, reader, sheets and notices. The popup or the window hosts it, one
// at a time. All state lives in the applet root, so moving the view keeps the feed and the article.
FocusScope {
    id: mainView

    required property var applet
    // The view is already in a window, so it offers no button to open one.
    property bool windowed: false

    // A file dialog goes away with the view that opened it.
    Component.onDestruction: {
        leaving = true
        applet.filePickerOpen = false
    }
    // A deferred takeFocus() can still run while the view goes away.
    property bool leaving: false

    // --------------------------------------------------------------- layout
    // One pane in a narrow popup; list and reader side by side from 38 grid units; the source
    // sidebar as well from 56, as Mail does when its window grows. The thresholds keep the reader
    // at 20 grid units or more, so it never ends up a sliver at the edge.
    // A window is always one page, after Instapaper: the list, the sources or the article fills it,
    // set in a centred column.
    readonly property real pageColumn: Kirigami.Units.gridUnit * 42
    readonly property int panes: windowed ? 1
                               : width >= Kirigami.Units.gridUnit * 56 ? 3
                               : width >= Kirigami.Units.gridUnit * 38 ? 2 : 1
    readonly property bool split: panes > 1

    // Beside the reader, the article follows the selection, as in Mail. A short delay lets a
    // run of key presses pass without loading every article on the way.
    Timer {
        id: followSelection
        interval: 180
        onTriggered: {
            var row = applet.items[applet.currentRow]
            if (row && (row.id !== applet.currentItemId || !applet.readerOpen))
                applet.openItem(row.id)
        }
    }

    // -------------------------------------------------------------- keyboard
    readonly property bool sheetOpen: applet.confirmMarkAllOpen || applet.updateDialogOpen
                                      || applet.addFeedOpen || applet.settingsOpen

    // Sheets focus their own first control. Everything else starts on the article or the list.
    function takeFocus() {
        if (leaving || busyShown || sheetOpen || sourcesOpen || list.searchFocused)
            return
        if (applet.readerOpen && !split)
            reader.takeFocus()
        else
            list.takeFocus()
    }

    // Plasma focuses the first header button when the popup opens, so claim the focus after it.
    onActiveFocusChanged: if (activeFocus) Qt.callLater(takeFocus)
    onSheetOpenChanged: if (!sheetOpen) Qt.callLater(takeFocus)
    Component.onCompleted: Qt.callLater(takeFocus)

    Connections {
        target: mainView.applet
        function onReaderOpenChanged() { Qt.callLater(mainView.takeFocus) }
    }

    // One level per press. False when nothing is open, so Plasma closes the popup.
    // Sources page for the narrow layouts; from 56 grid units the sidebar shows the same list.
    property bool sourcesOpen: false
    onPanesChanged: if (panes === 3) sourcesOpen = false

    function openSourcesDrawer() {
        sourcesFilter.text = ""
        sourcesOpen = true
        drawerSources.focusList()
    }

    function goBack() {
        if (sourcesOpen) {
            sourcesOpen = false
            list.takeFocus()
        } else if (applet.confirmMarkAllOpen)
            applet.confirmMarkAllOpen = false
        else if (applet.updateDialogOpen)
            applet.updateDialogOpen = false
        else if (applet.addFeedOpen)
            applet.addFeedOpen = false
        else if (applet.settingsOpen)
            applet.settingsOpen = false
        else if (applet.readerOpen)
            applet.readerOpen = false
        else if (list.searchShown)
            list.closeSearch()
        else
            return false
        return true
    }

    // Keys that the focused control did not use arrive here. Text fields keep their letters.
    function handleKey(event) {
        if (event.key === Qt.Key_Escape)
            return goBack()
        if (event.key === Qt.Key_F1) {
            applet.showKeyboardHelp()
            return true
        }
        if (sheetOpen)
            return false
        var plain = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
        if (event.matches(StandardKey.Find) || (plain && event.key === Qt.Key_Slash)) {
            applet.readerOpen = false
            list.openSearch()
        } else if (event.matches(StandardKey.Undo) && applet.undoMarkAll !== null) {
            applet.undoMarkAllRead()
        } else if (event.matches(StandardKey.New)) {
            applet.addFeedFolder = ""
            applet.addFeedOpen = true
        } else if (event.modifiers === Qt.ControlModifier && event.key === Qt.Key_Comma) {
            applet.settingsOpen = true
        } else if (event.matches(StandardKey.Refresh) || (plain && event.key === Qt.Key_R)) {
            applet.startRefresh()
        } else if (event.modifiers === Qt.ShiftModifier && event.key === Qt.Key_A
                   && !applet.readerOpen) {
            applet.requestMarkAll()
        } else {
            return false
        }
        return true
    }
    Keys.onPressed: (event) => event.accepted = handleKey(event)

    // Everything visible, in one item, so the busy dialog can blur all of it.
    Item {
        id: content
        anchors.fill: parent

        Rectangle {
            anchors.fill: parent
            color: Kirigami.Theme.backgroundColor
            radius: Kirigami.Units.smallSpacing
        }

        RowLayout {
            anchors.fill: parent
            anchors.margins: 1
            spacing: 0
            // Tab must stay inside an open sheet.
            enabled: !mainView.sheetOpen

            Sidebar {
                Layout.fillHeight: true
                Layout.preferredWidth: Kirigami.Units.gridUnit * 12
                visible: mainView.panes === 3
                feeds: applet.feeds
                folders: applet.folders
                counts: applet.counts
                view: applet.view
                selectedFeedId: applet.selectedFeedId
                selectedFolder: applet.selectedFolder
                iconFor: (feedId) => applet.feedIcon(feedId)
                accent: list.starAccent
                onSourceSelected: (kind, value) => list.sourceSelected(kind, value)
            }
            Rectangle {
                visible: mainView.panes === 3
                Layout.fillHeight: true
                implicitWidth: 1
                color: Kirigami.Theme.textColor
                opacity: 0.1
            }

            ArticleList {
                id: list
                Layout.fillHeight: true
                Layout.fillWidth: !mainView.split
                Layout.preferredWidth: mainView.split ? Kirigami.Units.gridUnit * 19 : -1
                Layout.minimumWidth: Kirigami.Units.gridUnit * 14
                visible: mainView.split || !applet.readerOpen
                sidebarShown: mainView.panes === 3
                textScale: (applet.prefs.list_scale || 100) / 100
                items: applet.items
                starOverrides: applet.starOverrides
                total: applet.totalItems
                currentItemId: applet.currentItemId
                view: applet.view
                loading: applet.loadingItems
                refreshRunning: applet.refreshRunning
                searchText: applet.searchText
                backendUp: applet.backendUp
                serverStars: applet.serverStars
                backendEverUp: applet.backendEverUp
                backendStopped: applet.backendStoppedByUser
                windowed: mainView.windowed
                pageColumn: mainView.pageColumn
                backendRetrying: !applet.backendUp && !applet.backendStoppedByUser
                updateVersion: applet.updateVersion
                statusMessage: applet.statusMessage
                selectionTitle: applet.selectedTitle()
                thumbBase: applet.channelPort > 0
                           ? "http://127.0.0.1:" + applet.channelPort + "/api/thumb?id=" : ""
                iconFor: (feedId) => applet.feedIcon(feedId)
                selectedFeedId: applet.selectedFeedId
                selectedFolder: applet.selectedFolder
                feeds: applet.feeds
                folders: applet.folders
                currentRow: applet.currentRow
                onRowMoved: (index) => {
                    applet.currentRow = index
                    if (mainView.split)
                        followSelection.restart()
                }
                onReadToggled: (id, read) => applet.setRead(id, !read)
                onItemActivated: (id) => applet.openItem(id)
                onStarToggled: (id, starred) => applet.toggleStar(id, starred)
                onViewRequested: (name) => { applet.view = name; applet.loadItems(true) }
                onSearchChanged: (text) => { applet.searchText = text; searchTimer.restart() }
                onRefreshRequested: applet.startRefresh()
                onMarkAllRequested: applet.requestMarkAll()
                onSourceSelected: (kind, value) => {
                    if (kind === "view")
                        applet.selectSmart(value)
                    else if (kind === "folder")
                        applet.selectFolder(value)
                    else
                        applet.selectFeed(Number(value))
                }
                onAddFeedRequested: { applet.addFeedFolder = ""; applet.addFeedOpen = true }
                onSettingsRequested: applet.settingsOpen = true
                onSourcesRequested: mainView.openSourcesDrawer()
                onLoadMoreRequested: applet.loadMore()
                onRestartRequested: applet.backendAction("restart")
                onUpdateRequested: applet.showUpdate()
                onUpdateSkipRequested: applet.skipUpdate()
                onWindowRequested: applet.openWindow()
                // Global Spinner
                spinnerLoading: applet.spinnerLoading
            }

            Rectangle {
                visible: mainView.split
                Layout.fillHeight: true
                implicitWidth: 1
                color: Kirigami.Theme.textColor
                opacity: 0.1
            }

            ReaderView {
                id: reader
                Layout.fillHeight: true
                Layout.fillWidth: true
                visible: mainView.split || applet.readerOpen
                showBack: !mainView.split
                backLabel: applet.selectedTitle()

                // Covers the last article once the reader is closed beside the list.
                Rectangle {
                    anchors.fill: parent
                    visible: mainView.split && !applet.readerOpen
                    color: Kirigami.Theme.backgroundColor
                    Kirigami.PlaceholderMessage {
                        anchors.centerIn: parent
                        width: parent.width - Kirigami.Units.gridUnit * 4
                        icon.name: "mail-read"
                        text: i18n("No Article Selected")
                        explanation: i18n("Choose an article from the list.")
                    }
                }
                article: applet.article
                lastItemId: applet.currentItemId
                readBg: applet.readBg
                readFg: applet.readFg
                readLink: applet.readLink
                bodyFamily: applet.bodyFamily
                bodyFontSize: applet.bodyFontSize
                lineHeightPercent: applet.prefs.line_height || 160
                paddingPercent: applet.readerPadding
                themeName: applet.readerTheme
                prefs: applet.prefs
                compactMode: mainView.width < Kirigami.Units.gridUnit * 34
                feedTitle: applet.article ? (applet.article.feed_title || "") : ""
                feedIcon: applet.article ? applet.feedIcon(applet.article.feed_id) : ""
                onClosed: applet.readerOpen = false
                onProgressReported: (id, percent) => applet.saveProgress(id, percent)
                onAdjacentRequested: (step) => applet.openAdjacent(step)
                onStarToggled: (id, starred) => applet.toggleStar(id, starred)
                onOpenExternal: (url) => Qt.openUrlExternally(url)
                onReextractRequested: applet.reextractCurrent()
                windowed: mainView.windowed
                onOpenWindowRequested: applet.openWindow()
                onPrefsEdited: (values) => applet.setPrefs(values)
                onFontScaleChanged: (delta) => applet.setPref("font_scale",
                    Math.max(80, Math.min(170, applet.fontScale + delta)))
            }
        }

        // Mail's Mailboxes page: it slides in from the left over the list column and goes back
        // the same way. Choosing a row, Done or Esc returns to the list.
        Item {
            id: sourcesPage
            // list.x and list.y count from the RowLayout, which has a margin.
            x: list.parent.x + list.x
            y: list.parent.y + list.y
            width: list.width
            height: list.height
            clip: true
            visible: mainView.sourcesOpen || pagePanel.x > -pagePanel.width
            z: 5

            Rectangle {
                id: pagePanel
                readonly property real inset: mainView.windowed
                    ? Math.max(0, (width - mainView.pageColumn) / 2) : 0
                width: parent.width
                height: parent.height
                x: mainView.sourcesOpen ? 0 : -width
                Behavior on x { NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
                Kirigami.Theme.colorSet: Kirigami.Theme.Window
                Kirigami.Theme.inherit: false
                color: Kirigami.Theme.backgroundColor
                Accessible.role: Accessible.Pane
                Accessible.name: i18n("Sources")

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: pagePanel.inset
                    anchors.rightMargin: pagePanel.inset
                    anchors.topMargin: Kirigami.Units.smallSpacing
                    spacing: Kirigami.Units.smallSpacing

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.leftMargin: Kirigami.Units.gridUnit * 0.8
                        Layout.rightMargin: Kirigami.Units.gridUnit * 0.8
                        spacing: Kirigami.Units.smallSpacing
                        PlasmaComponents3.Label {
                            Layout.fillWidth: true
                            text: i18n("Sources")
                            elide: Text.ElideRight
                            font.weight: Font.Bold
                            font.pixelSize: Math.round(Kirigami.Units.gridUnit * (mainView.windowed ? 1.8 : 1.35))
                            Accessible.role: Accessible.Heading
                        }
                        PlasmaComponents3.ToolButton {
                            objectName: "done-button"
                            text: i18n("Done")
                            icon.name: "dialog-ok-apply"
                            display: AbstractButton.TextBesideIcon
                            onClicked: mainView.goBack()
                            PlasmaComponents3.ToolTip { text: i18n("Back to the list (Esc)") }
                        }
                    }

                    Kirigami.SearchField {
                        id: sourcesFilter
                        Layout.fillWidth: true
                        Layout.leftMargin: Kirigami.Units.gridUnit * 0.8
                        Layout.rightMargin: Kirigami.Units.gridUnit * 0.8
                        placeholderText: i18n("Search")
                        delaySearch: false
                        Accessible.name: i18n("Filter sources")
                        Keys.onDownPressed: drawerSources.focusList()
                        onAccepted: {
                            if (drawerSources.currentIndex >= 0)
                                drawerSources.focusList()
                        }
                    }

                    Sidebar {
                        id: drawerSources
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        grouped: true
                        chooseOnMove: false
                        filter: sourcesFilter.text
                        feeds: applet.feeds
                        folders: applet.folders
                        counts: applet.counts
                        view: applet.view
                        selectedFeedId: applet.selectedFeedId
                        selectedFolder: applet.selectedFolder
                        iconFor: (feedId) => applet.feedIcon(feedId)
                        onSourceSelected: (kind, value) => {
                            mainView.sourcesOpen = false
                            list.sourceSelected(kind, value)
                            list.takeFocus()
                        }
                    }
                }
            }
        }

        AddFeedSheet {
            anchors.fill: parent
            visible: applet.addFeedOpen
            folders: applet.folders
            presetFolder: applet.addFeedFolder
            onAccepted: (url, folder) => applet.addFeed(url, folder)
            onCancelled: applet.addFeedOpen = false
            onSpinnerRequested: (on) => applet.spinnerLoading = on
            onImportOpml: (text) => applet.importOpml(text)
            onNoticeRequested: (text) => applet.showNotice(text)
            onPickerOpenChanged: applet.filePickerOpen = pickerOpen
        }

        UpdateDialog {
            anchors.fill: parent
            visible: applet.updateDialogOpen
            installedVersion: applet.installedVersion
            version: applet.updateVersion
            notes: applet.updateNotes
            publishedAt: applet.updatePublished
            url: applet.updateUrl
            loading: applet.updateNotesLoading
            errorText: applet.updateNotesError
            onOpenRequested: applet.openUpdate()
            onSkipRequested: {
                applet.skipUpdate()
                applet.updateDialogOpen = false
            }
            onDismissed: applet.updateDialogOpen = false
        }

        SettingsSheet {
            anchors.fill: parent
            visible: applet.settingsOpen
            prefs: applet.prefs
            feeds: applet.feeds
            backendUp: applet.backendUp
            exportDir: applet.exportDir
            connectionMode: applet.connectionMode
            backendPort: applet.configuredPort
            socketPath: applet.configuredSocket
            backendEndpoint: applet.backendEndpointText
            updateCheckEnabled: applet.config.updateCheck
            installedVersion: applet.installedVersion
            updateVersion: applet.updateVersion
            skippedVersion: applet.config.skippedVersion || ""
            onUpdateCheckToggled: (enabled) => {
                applet.config.updateCheck = enabled
                if (enabled)
                    applet.checkForUpdate(true)
                else
                    applet.updateVersion = ""
            }
            onUpdateCheckRequested: applet.checkForUpdate(true)
            onUpdateDetailsRequested: applet.showUpdate()
            updateChecking: applet.updateChecking
            iconsRunning: applet.iconsRunning
            iconsDone: applet.iconsDone
            iconsTotal: applet.iconsTotal
            onIconsRefreshRequested: applet.refreshIcons()
            onUpdateSkipCleared: {
                applet.config.skippedVersion = ""
                applet.checkForUpdate(true)
            }
            onClosed: applet.settingsOpen = false
            onPickerOpenChanged: applet.filePickerOpen = pickerOpen
            onBackendSettingsChanged: (mode, port, path) => applet.setBackendConnection(mode, port, path)
            onBackendActionRequested: (action) => applet.backendAction(action)
            onPrefChanged: (key, value) => applet.setPref(key, value)
            onPrefsPatched: (values) => applet.setPrefs(values)
            onRefreshNowRequested: applet.startRefresh()
            onImportOpml: (text) => applet.importOpml(text)
            onDeleteFeedRequested: (id) => applet.deleteFeed(id)
            onSubscriptionsChanged: applet.loadState(false)
            onDatabaseCleaned: applet.loadState(true)
        onKeyboardHelpRequested: applet.showKeyboardHelp()
            onAddFeedRequested: (folder) => {
                applet.addFeedFolder = folder
                applet.settingsOpen = false
                applet.addFeedOpen = true
            }
            onFeedsAdded: (added, failed) => {
                applet.settingsOpen = false
                applet.loadState(true)
                if (failed === 0)
                    applet.showNotice(added === 1 ? i18n("Added 1 feed")
                                                : i18n("Added %1 feeds", added))
                else
                    applet.showNotice(i18n("Added %1, %2 failed", added, failed))
            }
            onSpinnerRequested: (on) => applet.spinnerLoading = on
        }

        // One explicit confirmation for the destructive sweep instead of a timing window.
        ConfirmSheet {
            anchors.fill: parent
            visible: applet.confirmMarkAllOpen
            title: i18n("Mark All as Read?")
            message: applet.scopeUnread < 0
                     ? i18n("Unread items in %1 become read.", applet.scopeLabel)
                     : applet.scopeUnread === 1
                     ? i18n("1 unread item in %1 becomes read.", applet.scopeLabel)
                     : i18n("%1 unread items in %2 become read.", applet.scopeUnread, applet.scopeLabel)
            detail: i18n("You can undo this for a few seconds.")
            confirmLabel: i18n("Mark All as Read")
            confirmIcon: "mail-mark-read"
            onConfirmed: applet.markAllRead()
            onCancelled: applet.confirmMarkAllOpen = false
        }
        // Kirigami InlineMessage over the bottom of the view: the standard KDE way to report a
        // finished action with an Undo. Esc or the close button dismisses it.
        Kirigami.InlineMessage {
            id: noticeBar
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: Kirigami.Units.largeSpacing
            type: Kirigami.MessageType.Positive
            showCloseButton: true
            text: applet.notice
            visible: applet.notice.length > 0
            Accessible.role: Accessible.AlertMessage
            Accessible.name: applet.notice
            // The close button sets visible to false and drops the binding: clear the notice, then
            // bind again so the next notice shows.
            onVisibleChanged: {
                if (!visible && applet.notice.length > 0) {
                    applet.notice = ""
                    visible = Qt.binding(() => mainView.applet.notice.length > 0)
                }
            }
            actions: [
                Kirigami.Action {
                    text: i18n("Undo")
                    icon.name: "edit-undo"
                    visible: mainView.applet.undoMarkAll !== null
                    onTriggered: mainView.applet.undoMarkAllRead()
                }
            ]

            Connections {
                target: mainView.applet
                function onNoticeChanged() {
                    if (mainView.applet.notice.length > 0)
                        noticeBar.Accessible.announce(mainView.applet.notice)
                }
            }
        }
    }

    // ------------------------------------------------------------ busy dialog
    // Shown while a write that changes many rows runs (Api.busyRoutes): the view behind it blurs
    // and takes no input, so nobody acts on rows that are about to change. It stays at least
    // 400 ms, so a fast write does not flash.
    property bool busyShown: false
    property string busyKind: ""

    function busyLabel(kind) {
        switch (kind) {
        case "add": return i18n("Adding feeds…")
        case "delete": return i18n("Deleting the feed…")
        case "deleteAll": return i18n("Deleting all feeds…")
        case "save": return i18n("Saving…")
        case "markAll": return i18n("Marking articles as read…")
        case "undo": return i18n("Restoring unread articles…")
        case "import": return i18n("Importing feeds…")
        case "clean": return i18n("Cleaning up the database…")
        }
        return i18n("Working…")
    }

    Connections {
        target: mainView.applet
        function onBusyCountChanged() {
            if (mainView.applet.busyCount > 0) {
                mainView.busyKind = mainView.applet.busyKind
                if (!mainView.busyShown) {
                    mainView.busyShown = true
                    busyMinimum.restart()
                    busyOverlay.forceActiveFocus()
                }
            } else if (!busyMinimum.running) {
                mainView.endBusy()
            }
        }
    }

    function endBusy() {
        if (!busyShown)
            return
        busyShown = false
        Qt.callLater(takeFocus)
    }

    Timer {
        id: busyMinimum
        interval: 400
        onTriggered: if (mainView.applet.busyCount === 0) mainView.endBusy()
    }

    FocusScope {
        id: busyOverlay
        anchors.fill: parent
        visible: mainView.busyShown
        z: 100
        Keys.onPressed: (event) => event.accepted = true

        MultiEffect {
            anchors.fill: parent
            source: content
            autoPaddingEnabled: false
            blurEnabled: true
            blur: 0.7
            blurMax: 32
        }
        Rectangle {
            anchors.fill: parent
            color: "black"
            opacity: 0.25
        }
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onWheel: (wheel) => wheel.accepted = true
        }

        Kirigami.ShadowedRectangle {
            anchors.centerIn: parent
            width: Math.min(parent.width - Kirigami.Units.gridUnit * 2,
                            Math.max(Kirigami.Units.gridUnit * 12,
                                     busyText.implicitWidth + Kirigami.Units.gridUnit * 2))
            height: busyColumn.implicitHeight + Kirigami.Units.gridUnit * 1.6
            radius: Kirigami.Units.cornerRadius * 2
            color: Kirigami.Theme.backgroundColor
            shadow.size: Kirigami.Units.gridUnit * 1.5
            shadow.yOffset: 3
            shadow.color: Qt.rgba(0, 0, 0, 0.35)
            Accessible.role: Accessible.AlertMessage
            Accessible.name: busyText.text

            ColumnLayout {
                id: busyColumn
                anchors.centerIn: parent
                spacing: Kirigami.Units.largeSpacing
                PlasmaComponents3.BusyIndicator {
                    Layout.alignment: Qt.AlignHCenter
                    running: busyOverlay.visible
                    implicitWidth: Kirigami.Units.iconSizes.large
                    implicitHeight: implicitWidth
                }
                PlasmaComponents3.Label {
                    id: busyText
                    Layout.alignment: Qt.AlignHCenter
                    text: mainView.busyLabel(mainView.busyKind)
                }
            }
        }
    }
}
