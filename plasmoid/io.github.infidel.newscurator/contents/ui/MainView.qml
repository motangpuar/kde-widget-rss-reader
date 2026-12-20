import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3

// Everything the user sees: list, reader, sheets and notices. The popup or the window hosts it, one
// at a time. All state lives in the applet root, so moving the view keeps the feed and the article.
Item {
    id: mainView

    required property var applet
    // The view is already in a window, so it offers no button to open one.
    property bool windowed: false

    // A file dialog goes away with the view that opened it.
    Component.onDestruction: applet.filePickerOpen = false

    Rectangle {
        anchors.fill: parent
        color: Kirigami.Theme.backgroundColor
        radius: Kirigami.Units.smallSpacing
    }

    RowLayout {
        anchors.fill: parent
        anchors.margins: 1
        spacing: 0

        // One pane at a time: the reader replaces the list at every widget size. A side-by-side
        // split broke down as soon as the widget was resized (both panes fought over the width
        // and the reader ended up a sliver at the edge), and the reader caps its own text width.
        ArticleList {
            id: list
            Layout.fillHeight: true
            Layout.fillWidth: !applet.readerOpen
            Layout.minimumWidth: Kirigami.Units.gridUnit * 14
            visible: !applet.readerOpen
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
            onLoadMoreRequested: applet.loadMore()
            onRestartRequested: applet.backendAction("restart")
            onUpdateRequested: applet.showUpdate()
            onUpdateSkipRequested: applet.skipUpdate()
            onWindowRequested: applet.openWindow()
            // Global Spinner
            spinnerLoading: applet.spinnerLoading
        }

        ReaderView {
            id: reader
            Layout.fillHeight: true
            Layout.fillWidth: true
            visible: applet.readerOpen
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
        title: i18n("Mark everything read?")
        message: applet.scopeUnread < 0
                 ? i18n("Unread items in %1 become read.", applet.scopeLabel)
                 : applet.scopeUnread === 1
                 ? i18n("1 unread item in %1 becomes read.", applet.scopeLabel)
                 : i18n("%1 unread items in %2 become read.", applet.scopeUnread, applet.scopeLabel)
        detail: i18n("The notice banner keeps an Undo button for a few seconds afterwards.")
        confirmLabel: i18n("Mark read")
        confirmIcon: "mail-mark-read"
        onConfirmed: applet.markAllRead()
        onCancelled: applet.confirmMarkAllOpen = false
    }
    Kirigami.ShadowedRectangle {
        id: noticeBar
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: Kirigami.Units.smallSpacing
        width: Math.min(parent.width - 2 * Kirigami.Units.smallSpacing,
                        noticeText.implicitWidth
                        + (undoButton.visible ? undoButton.implicitWidth : 0)
                        + closeButton.implicitWidth
                        + Kirigami.Units.gridUnit * 3)
        height: Math.max(noticeText.implicitHeight,
                         undoButton.visible ? undoButton.implicitHeight : 0,
                         closeButton.implicitHeight)
                + Kirigami.Units.smallSpacing * 2
        radius: Kirigami.Units.smallSpacing
        color: Kirigami.Theme.backgroundColor
        border.width: 1
        border.color: Kirigami.Theme.textColor
        opacity: applet.notice.length > 0 ? 0.97 : 0
        visible: opacity > 0

        shadow.size: Kirigami.Units.gridUnit
        shadow.yOffset: 2
        shadow.color: Qt.rgba(0, 0, 0, 0.35)

        Behavior on opacity { NumberAnimation { duration: 120 } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Kirigami.Units.smallSpacing * 2
            anchors.rightMargin: Kirigami.Units.smallSpacing
            spacing: Kirigami.Units.smallSpacing

            Text {
                id: noticeText
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: applet.notice
                color: Kirigami.Theme.textColor
                wrapMode: Text.Wrap
                maximumLineCount: 4
                elide: Text.ElideRight
                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.75)
            }

            PlasmaComponents3.Button {
                id: undoButton
                Layout.alignment: Qt.AlignVCenter
                visible: applet.undoMarkAll !== null
                text: i18n("Undo")
                icon.name: "edit-undo"
                onClicked: applet.undoMarkAllRead()
            }

            PlasmaComponents3.ToolButton {
                id: closeButton
                Layout.alignment: Qt.AlignTop
                icon.name: "window-close"
                display: AbstractButton.IconOnly
                onClicked: applet.notice = ""
                PlasmaComponents3.ToolTip { text: i18n("Dismiss") }
            }
        }
    }
}
