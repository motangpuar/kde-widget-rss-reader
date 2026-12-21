import QtQuick
import QtTest
import "../../plasmoid/io.github.infidel.newscurator/contents/ui" as Widget

// Drives MainView with real key events. `applet` stands in for the root of main.qml: it keeps the
// state and records the calls.
Item {
    id: scene
    // Popup size: one pane. The split tests widen the scene themselves.
    width: 460
    height: 700

    // Plasma provides these; components find them through the parent context.
    function i18n(text) {
        for (var i = 1; i < arguments.length; ++i)
            text = text.replace("%" + i, arguments[i])
        return text
    }
    function i18np(one, many, count) { return i18n(count === 1 ? one : many, count) }

    Timer { id: searchTimer }

    QtObject {
        id: applet

        property var calls: []
        function log(name, value) { calls = calls.concat([value === undefined ? name : name + ":" + value]) }

        property var items: []
        property int totalItems: items.length
        property int currentRow: 0
        property int currentItemId: 0
        property var article: null
        property bool readerOpen: false
        property bool confirmMarkAllOpen: false
        property bool updateDialogOpen: false
        property bool addFeedOpen: false
        property bool settingsOpen: false
        property bool filePickerOpen: false
        property string addFeedFolder: ""
        property string searchText: ""
        property string view: "unread"
        property string notice: ""
        property var undoMarkAll: null
        property var prefs: ({})
        property var config: ({ "updateCheck": true, "skippedVersion": "" })
        property var feeds: []
        property var counts: ({ "unread": 1180, "starred": 4, "all": 1202 })
        property var folders: []
        property var starOverrides: ({})
        property var serverStars: ({})
        property int selectedFeedId: 0
        property string selectedFolder: ""
        property bool loadingItems: false
        property bool refreshRunning: false
        property bool spinnerLoading: false
        property bool backendUp: true
        property bool backendEverUp: true
        property bool backendStoppedByUser: false
        property string statusMessage: ""
        property string updateVersion: ""
        property string updateNotes: ""
        property string updatePublished: ""
        property string updateUrl: ""
        property string updateNotesError: ""
        property bool updateNotesLoading: false
        property bool updateChecking: false
        property string installedVersion: "1.0.0"
        property int channelPort: 0
        property int configuredPort: 8770
        property string configuredSocket: ""
        property string connectionMode: "socket"
        property string backendEndpointText: ""
        property string exportDir: ""
        property bool iconsRunning: false
        property int iconsDone: 0
        property int iconsTotal: 0
        property color readBg: "white"
        property color readFg: "black"
        property color readLink: "blue"
        property string bodyFamily: "Noto Sans"
        property int bodyFontSize: 16
        property int readerPadding: 100
        property string readerTheme: "auto"
        property int fontScale: 100
        property string scopeLabel: "every feed"
        property int scopeUnread: items.length

        function selectedTitle() { return "Unread" }
        function selectSmart(name) { log("smart", name); view = name }
        function selectFolder(name) { log("folder", name) }
        function selectFeed(id) { log("feed", id) }
        function feedIcon(id) { return "" }
        function openItem(id) {
            log("open", id)
            currentItemId = id
            var blocks = []
            for (var i = 0; i < 60; ++i)
                blocks.push({ "type": "paragraph", "runs": [{ "text": "Paragraph " + i + " & more", "b": true }] })
            article = { "id": id, "title": "Article " + id, "starred": 0, "url": "", "blocks": blocks }
            readerOpen = true
        }
        function openAdjacent(step) { log("adjacent", step) }
        function toggleStar(id, starred) { log("star", id) }
        function setRead(id, read) { log("read", id + "=" + read) }
        function startRefresh() { log("refresh") }
        function requestMarkAll() { confirmMarkAllOpen = true }
        function markAllRead() { log("markAll"); confirmMarkAllOpen = false }
        function undoMarkAllRead() { log("undo") }
        function setPref(key, value) { log("pref", key + "=" + value) }
        function loadItems() {}
        function loadMore() {}
    }

    Loader {
        id: host
        anchors.fill: parent
        focus: true
        sourceComponent: Widget.MainView { applet: applet_ }
        property var applet_: applet
    }

    // Every accessible object below an item that matches.
    function collect(item, test, found) {
        if (test(item))
            found.push(item)
        for (var i = 0; i < item.children.length; ++i)
            collect(item.children[i], test, found)
        return found
    }

    TestCase {
        name: "Keyboard"
        when: windowShown

        function init() {
            scene.width = 460
            host.active = false
            applet.confirmMarkAllOpen = applet.addFeedOpen = applet.settingsOpen = false
            applet.readerOpen = false
            applet.currentRow = 0
            applet.searchText = ""
            var rows = []
            for (var i = 1; i <= 40; ++i)
                rows.push({ "id": i, "feed_id": 1, "title": "Title " + i, "author": "Ann", "read": i % 2,
                            "starred": 0, "summary": "", "url": "", "feed_title": "Feed", "published": 1000 })
            applet.items = rows
            host.active = true
            applet.calls = []
            wait(50)
        }

        function press(key, modifiers) {
            keyClick(key, modifiers || Qt.NoModifier)
            wait(20)
        }

        function test_list_moves_and_opens() {
            press(Qt.Key_Down)            // shows the ring on the first row
            compare(applet.currentRow, 0)
            press(Qt.Key_Down)
            press(Qt.Key_J)
            compare(applet.currentRow, 2)
            press(Qt.Key_K)
            compare(applet.currentRow, 1)
            verify(scene.Window.window.activeFocusItem.Accessible.name.startsWith("Title 2, "),
                   "the row has the focus, so a screen reader reads it")
            press(Qt.Key_S)
            press(Qt.Key_M)
            press(Qt.Key_Return)
            compare(applet.calls, ["star:2", "read:2=true", "open:2"])
        }

        function test_list_edges() {
            press(Qt.Key_Up)
            press(Qt.Key_Up)
            compare(applet.currentRow, 0)
            press(Qt.Key_End)
            compare(applet.currentRow, 39)
            press(Qt.Key_Down)
            compare(applet.currentRow, 39)
            press(Qt.Key_PageUp)
            verify(applet.currentRow < 39 && applet.currentRow > 0)
            press(Qt.Key_Home)
            compare(applet.currentRow, 0)
        }

        function test_row_survives_a_reload() {
            press(Qt.Key_Down)
            press(Qt.Key_Down)
            applet.items = applet.items.slice()
            wait(50)
            press(Qt.Key_Down)
            compare(applet.currentRow, 2)
            verify(scene.Window.window.activeFocusItem.Accessible.name.startsWith("Title 3, "))
        }

        function test_reader_keys_and_back() {
            press(Qt.Key_Return)
            verify(applet.readerOpen)
            wait(50)
            var flick = scene.collect(host.item, (i) => i.flickableDirection === Flickable.VerticalFlick
                                                        && i.visible, [])[0]
            press(Qt.Key_Space)
            verify(flick.contentY > 100, "Space scrolls")
            press(Qt.Key_Space, Qt.ShiftModifier)
            compare(flick.contentY, 0)
            press(Qt.Key_Right)
            press(Qt.Key_K)
            press(Qt.Key_S)
            press(Qt.Key_Plus)
            compare(applet.calls, ["open:1", "adjacent:1", "adjacent:-1", "star:1", "pref:font_scale=110"])
            press(Qt.Key_Escape)
            verify(!applet.readerOpen)
            press(Qt.Key_End)
            compare(applet.currentRow, 39, "the list has the focus again")
        }

        function test_search_keeps_its_letters() {
            press(Qt.Key_Slash)
            press(Qt.Key_R)
            press(Qt.Key_S)
            compare(applet.searchText, "rs")
            compare(applet.calls, [])
            press(Qt.Key_Escape)
            compare(applet.searchText, "")
            press(Qt.Key_R)
            compare(applet.calls, ["refresh"])
        }

        function test_sheets_take_and_return_focus() {
            press(Qt.Key_N, Qt.ControlModifier)
            verify(applet.addFeedOpen)
            press(Qt.Key_S)
            compare(applet.calls, [], "keys stay in the sheet")
            for (var i = 0; i < 12; ++i)
                press(Qt.Key_Tab)
            press(Qt.Key_Escape)
            verify(!applet.addFeedOpen)
            press(Qt.Key_Comma, Qt.ControlModifier)
            verify(applet.settingsOpen)
            press(Qt.Key_Escape)
            verify(!applet.settingsOpen)
            press(Qt.Key_A, Qt.ShiftModifier)
            verify(applet.confirmMarkAllOpen)
            press(Qt.Key_Space)
            compare(applet.calls, ["markAll"])
            press(Qt.Key_End)
            compare(applet.currentRow, 39)
        }

        function test_undo_key() {
            press(Qt.Key_Z, Qt.ControlModifier)
            compare(applet.calls, [])
            applet.undoMarkAll = { "ids": [1] }
            press(Qt.Key_Z, Qt.ControlModifier)
            applet.undoMarkAll = null
            compare(applet.calls, ["undo"])
        }

        // Tab visits the whole settings page, keeps each control in view and comes back round.
        function test_tab_walks_the_settings() {
            press(Qt.Key_Comma, Qt.ControlModifier)
            var first = scene.Window.window.activeFocusItem
            var seen = 0
            do {
                press(Qt.Key_Tab)
                var item = scene.Window.window.activeFocusItem
                var y = item.mapToItem(scene, 0, 0).y
                verify(y >= 0 && y + Math.min(item.height, 40) <= scene.height, item + " is out of view at " + y)
                seen += 1
            } while (item !== first && seen < 80)
            verify(seen > 10 && seen < 80, "visited " + seen)
            press(Qt.Key_PageUp)
            press(Qt.Key_Escape)
            verify(!applet.settingsOpen)
        }

        function test_escape_is_left_to_plasma_when_nothing_is_open() {
            verify(!host.item.goBack())
        }

        function test_every_button_has_a_name() {
            applet.settingsOpen = true
            wait(50)
            var buttons = scene.collect(host.item, (i) => i.hasOwnProperty("display") && i.hasOwnProperty("clicked"), [])
            verify(buttons.length > 20)
            // Hidden controls are not exposed to a screen reader.
            for (var i = 0; i < buttons.length; ++i) {
                if (!buttons[i].visible)
                    continue
                verify(String(buttons[i].text || buttons[i].Accessible.name).length > 0,
                       "unnamed button: " + buttons[i] + " icon " + buttons[i].icon.name
                       + " in " + buttons[i].parent)
            }
        }

        // Beside the list, the article follows the selection and the list keeps the focus.
        function test_split_view_follows_the_selection() {
            scene.width = 1200
            wait(100)
            press(Qt.Key_Down)
            press(Qt.Key_Down)
            wait(300)
            compare(applet.calls, ["open:2"])
            verify(applet.readerOpen)
            press(Qt.Key_Down)
            wait(300)
            compare(applet.calls, ["open:2", "open:3"])
            compare(applet.currentRow, 2, "the list still has the keys")
            press(Qt.Key_Escape)
            verify(!applet.readerOpen)
            press(Qt.Key_Up)
            compare(applet.currentRow, 1)
        }

        function test_sidebar_changes_the_source() {
            scene.width = 1200
            wait(100)
            var lists = scene.collect(host.item, (i) => i.Accessible.name === "Sources"
                                                       && i.hasOwnProperty("keyNavigationEnabled"), [])
            compare(lists.length, 1)
            lists[0].forceActiveFocus()
            press(Qt.Key_Down)
            press(Qt.Key_Down)
            compare(applet.calls, ["smart:starred", "smart:all"])
        }

        function test_row_label() {
            var rows = scene.collect(host.item, (i) => i.hasOwnProperty("keyNavigationEnabled") && i.count === 40, [])
            compare(rows.length, 1)
            verify(rows[0].itemAtIndex(1).Accessible.name.startsWith("Title 2, unread, Feed, Ann, "))
        }
    }
}
