import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3
import "Api.js" as Api
import "Typography.js" as Typography

Item {
    id: reader

    property var article: null
    // The window instance is already the window: no second one from here.
    property bool windowed: false

    readonly property color starAccent: Kirigami.Theme.highlightColor
    // The article id currently laid out, and the scroll offset that belongs to it. Replacing the
    // article object with a copy (star toggle, mark read) rebuilds the block column, so the offset
    // is restored instead of snapping to the top.
    property int shownArticleId: 0
    property real savedScrollY: 0

    onArticleChanged: {
        if (!article) {
            reportProgress()
            shownArticleId = 0
            savedScrollY = 0
            return
        }
        if (article.id === shownArticleId) {
            var target = savedScrollY
            Qt.callLater(function () {
                flick.contentY = Math.max(0, Math.min(target,
                                                     flick.contentHeight - flick.height))
            })
            return
        }
        reportProgress()
        shownArticleId = article.id
        savedScrollY = 0
        reportedProgress = article.progress | 0
        // Cover the article until its height stops changing, then jump to where the reader
        // stopped last time.
        rendering = true
        readingDown = false
        flick.contentY = 0
        settleTimer.restart()
        settleCap.restart()
    }

    // True while a newly opened article is still laying out; the view shows a spinner and takes
    // no scrolling, so the page cannot move under the reader.
    property bool rendering: false
    // Last scroll direction; a new article starts with the toolbar in view.
    property bool readingDown: false
    readonly property bool pointerAtTop: topHover.hovered
                                         && topHover.point.position.y < Kirigami.Units.gridUnit * 3
    HoverHandler { id: topHover; enabled: reader.windowed }
    // Highest percentage sent to the backend for the shown article.
    property int reportedProgress: 0
    signal progressReported(int id, int percent)

    function reportProgress() {
        if (!shownArticleId || rendering)
            return
        var pct = Math.round(progress * 100)
        if (pct > reportedProgress) {
            reportedProgress = pct
            progressReported(shownArticleId, pct)
        }
    }

    function finishRendering() {
        if (!rendering)
            return
        settleTimer.stop()
        settleCap.stop()
        var saved = article ? (article.progress | 0) : 0
        if (saved > 0 && saved < 100) {
            var room = flick.contentHeight - flick.height
            flick.contentY = Math.max(0, Math.round(room * saved / 100))
        }
        rendering = false
        // A page that fits counts as read to the end.
        Qt.callLater(reportProgress)
    }
    onVisibleChanged: if (!visible) reportProgress()

    // Restarted on every height change: the layout counts as done after 300 ms of quiet.
    Timer { id: settleTimer; interval: 300; onTriggered: reader.finishRendering() }
    // Slow images must not hold the article hostage.
    Timer { id: settleCap; interval: 2500; onTriggered: reader.finishRendering() }
    // Save the position once scrolling pauses, not on every pixel.
    Timer { id: progressTimer; interval: 1200; onTriggered: reader.reportProgress() }
    Component.onDestruction: reportProgress()
    property int lastItemId: 0
    property color readBg: Kirigami.Theme.backgroundColor
    property color readFg: Kirigami.Theme.textColor
    property color readLink: Kirigami.Theme.linkColor
    property string bodyFamily: "Noto Sans"
    property int bodyFontSize: 14
    property int lineHeightPercent: 160
    property int paddingPercent: 100
    property string themeName: "auto"
    property bool compactMode: false
    property string feedTitle: ""
    property string feedIcon: ""
    // Reader typography is edited from the toolbar menu and written to the same prefs as the
    // settings sheet, so neither surface can drift.
    property var prefs: ({})
    readonly property var fonts: Typography.fontChoices(Qt.fontFamilies())

    signal adjacentRequested(int step)

    function takeFocus() {
        flick.forceActiveFocus()
    }

    function scrollBy(distance) {
        flick.contentY = Math.max(0, Math.min(flick.contentHeight - flick.height,
                                              flick.contentY + distance))
    }

    Keys.onPressed: (event) => {
        if (event.modifiers & (Qt.AltModifier | Qt.MetaModifier))
            return
        var zoom = event.key === Qt.Key_Plus || event.key === Qt.Key_Equal ? 10
                 : event.key === Qt.Key_Minus ? -10 : 0
        if (zoom !== 0) {
            reader.fontScaleChanged(zoom)
            event.accepted = true
            return
        }
        if (event.modifiers & Qt.ControlModifier)
            return
        var line = reader.bodyFontSize * 4
        var page = flick.height * 0.9
        switch (event.key) {
        case Qt.Key_Down: scrollBy(line); break
        case Qt.Key_Up: scrollBy(-line); break
        case Qt.Key_Space: scrollBy(event.modifiers & Qt.ShiftModifier ? -page : page); break
        case Qt.Key_PageDown: scrollBy(page); break
        case Qt.Key_PageUp: scrollBy(-page); break
        case Qt.Key_Home: flick.contentY = 0; break
        case Qt.Key_End: scrollBy(flick.contentHeight); break
        case Qt.Key_J:
        case Qt.Key_Right: reader.adjacentRequested(1); break
        case Qt.Key_K:
        case Qt.Key_Left: reader.adjacentRequested(-1); break
        case Qt.Key_Backspace: reader.closed(); break
        case Qt.Key_S:
            if (reader.article)
                reader.starToggled(reader.article.id, reader.article.starred === 1)
            break
        case Qt.Key_B:
            if (reader.article && reader.article.url)
                reader.openExternal(reader.article.url)
            break
        default: return
        }
        event.accepted = true
    }

    // The reader replaces the list in one pane and offers a way back; beside the list it does not.
    property bool showBack: true
    property string backLabel: i18n("Back")

    signal closed()
    signal starToggled(int id, bool starred)
    signal openExternal(string url)
    signal reextractRequested()
    signal openWindowRequested()
    signal fontScaleChanged(int delta)
    signal prefsEdited(var values)

    readonly property real maxTextWidth: Math.min(Math.max(width - Kirigami.Units.gridUnit * 3, 200),
                                                  Kirigami.Units.gridUnit * 34)
    // The padding setting scales the side margin, so wider padding reads as a narrower column
    // and narrow padding lets the text use more of the width.
    readonly property real basePadding: Math.max(Kirigami.Units.smallSpacing, (width - maxTextWidth) / 2)
    readonly property real sidePadding: Math.min(width / 2 - Kirigami.Units.gridUnit,
                                                 Math.max(Kirigami.Units.smallSpacing * 2,
                                                          basePadding * paddingPercent / 100))
    readonly property real columnWidth: Math.max(Kirigami.Units.gridUnit * 10, width - sidePadding * 2)
    readonly property real progress: {
        if (!flick.contentHeight || flick.contentHeight <= flick.height)
            return 1
        return Math.max(0, Math.min(1, flick.contentY / (flick.contentHeight - flick.height)))
    }

    function blockFor(loader) {
        var data = loader ? loader.blockData : undefined
        return data === undefined || data === null ? ({}) : data
    }

    function componentFor(kind) {
        switch (kind) {
        case "paragraph": return paragraphComponent
        case "heading": return headingComponent
        case "image": return imageComponent
        case "list": return listComponent
        case "quote": return quoteComponent
        case "code": return codeComponent
        case "divider": return dividerComponent
        default: return null
        }
    }

    Rectangle {
        anchors.fill: parent
        color: reader.readBg
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ------------------------------------------------------------ toolbar
        // In a window it lies over the page and slides away while reading down, as in Instapaper.
        // Scrolling up, the pointer at the top edge or the keyboard focus brings it back.
        Item {
            id: toolbarBlock
            Layout.fillWidth: true
            implicitHeight: toolbarColumn.implicitHeight
            z: 1
            readonly property bool away: reader.windowed && reader.readingDown && !lookPanel.visible
                                         && !toolbarFocus.activeFocus && !reader.pointerAtTop
            enabled: !away
            transform: Translate {
                y: toolbarBlock.away ? -toolbarBlock.height : 0
                Behavior on y { NumberAnimation { duration: Kirigami.Units.longDuration; easing.type: Easing.OutCubic } }
            }
            Rectangle { anchors.fill: parent; color: reader.readBg }
            FocusScope {
                id: toolbarFocus
                anchors.fill: parent
                ColumnLayout {
                    id: toolbarColumn
                    anchors.left: parent.left
                    anchors.right: parent.right
                    spacing: 0
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.margins: Kirigami.Units.smallSpacing
                        spacing: Kirigami.Units.smallSpacing / 2

                        PlasmaComponents3.ToolButton {
                            visible: reader.showBack
                            icon.name: "go-previous"
                            text: reader.backLabel
                            display: AbstractButton.TextBesideIcon
                            Accessible.name: i18n("Back to %1", reader.backLabel)
                            onClicked: reader.closed()
                            PlasmaComponents3.ToolTip { text: i18n("Back to the list (Esc)") }
                        }

                        Item { Layout.fillWidth: true }

                        PlasmaComponents3.ToolButton {
                            text: reader.article && reader.article.starred === 1 ? i18n("Remove star")
                                                                                 : i18n("Add star")
                            icon.name: reader.article && reader.article.starred === 1 ? "rating" : "rating-unrated"
                            display: AbstractButton.IconOnly
                            enabled: !!reader.article
                            onClicked: reader.starToggled(reader.article.id, reader.article.starred === 1)
                            PlasmaComponents3.ToolTip { text: parent.text + " (S)" }
                        }

                        // Apple's reader toolbar: one Aa button for everything about the text, then the window
                        // and the browser. The panel opens under Aa, as Safari's does.
                        PlasmaComponents3.ToolButton {
                            id: lookButton
                            objectName: "look-button"
                            text: i18n("Text appearance")
                            display: AbstractButton.IconOnly
                            checkable: true
                            checked: lookPanel.opened
                            onClicked: lookPanel.opened ? lookPanel.close() : lookPanel.open()
                            PlasmaComponents3.ToolTip { text: parent.text }
                            contentItem: PlasmaComponents3.Label {
                                text: "Aa"
                                font.weight: Font.DemiBold
                                font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.85)
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }

                            Popup {
                                id: lookPanel
                                y: lookButton.height + Kirigami.Units.smallSpacing
                                width: Math.min(reader.width - Kirigami.Units.smallSpacing * 2,
                                                Kirigami.Units.gridUnit * 15)
                                // Right edge under the button's right edge where it fits, never past either
                                // edge of the reader. Measured on open: a binding on mapToItem never updates.
                                onAboutToShow: {
                                    var buttonX = lookButton.mapToItem(reader, 0, 0).x
                                    x = Math.max(Kirigami.Units.smallSpacing - buttonX,
                                                 Math.min(lookButton.width - width,
                                                          reader.width - Kirigami.Units.smallSpacing - buttonX - width))
                                }
                                padding: Kirigami.Units.largeSpacing
                                focus: true
                                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
                                onClosed: reader.takeFocus()

                                background: Kirigami.ShadowedRectangle {
                                    radius: Kirigami.Units.cornerRadius * 3
                                    color: Kirigami.Theme.backgroundColor
                                    shadow.size: Kirigami.Units.gridUnit
                                    shadow.yOffset: 3
                                    shadow.color: Qt.rgba(0, 0, 0, 0.3)
                                }

                                contentItem: ColumnLayout {
                                    Accessible.role: Accessible.Dialog
                                    Accessible.name: i18n("Text appearance")
                                    spacing: Kirigami.Units.largeSpacing

                                    // Smaller | size | Larger, as one rounded control.
                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: Kirigami.Units.gridUnit * 2.2
                                        radius: Kirigami.Units.cornerRadius * 2
                                        color: Qt.rgba(Kirigami.Theme.textColor.r, Kirigami.Theme.textColor.g,
                                                       Kirigami.Theme.textColor.b, 0.07)
                                        RowLayout {
                                            anchors.fill: parent
                                            spacing: 0
                                            PlasmaComponents3.ToolButton {
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                text: i18n("Smaller text")
                                                enabled: (reader.prefs.font_scale || 100) > 80
                                                onClicked: reader.fontScaleChanged(-10)
                                                contentItem: PlasmaComponents3.Label {
                                                    text: "A"
                                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.7)
                                                    horizontalAlignment: Text.AlignHCenter
                                                    verticalAlignment: Text.AlignVCenter
                                                }
                                            }
                                            PlasmaComponents3.Label {
                                                text: i18n("%1%", reader.prefs.font_scale || 100)
                                                opacity: 0.7
                                                font.features: { "tnum": 1 }
                                            }
                                            PlasmaComponents3.ToolButton {
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                text: i18n("Larger text")
                                                enabled: (reader.prefs.font_scale || 100) < 170
                                                onClicked: reader.fontScaleChanged(10)
                                                contentItem: PlasmaComponents3.Label {
                                                    text: "A"
                                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 1.15)
                                                    horizontalAlignment: Text.AlignHCenter
                                                    verticalAlignment: Text.AlignVCenter
                                                }
                                            }
                                        }
                                    }

                                    // One circle per theme; the current one has a ring.
                                    RowLayout {
                                        Layout.alignment: Qt.AlignHCenter
                                        spacing: Kirigami.Units.largeSpacing
                                        Repeater {
                                            model: Typography.THEMES
                                            delegate: AbstractButton {
                                                id: swatch
                                                required property var modelData
                                                readonly property bool current: (reader.prefs.reader_theme || "auto")
                                                                                === modelData.value
                                                text: i18n("%1 theme", i18n(modelData.label))
                                                checkable: true
                                                checked: current
                                                implicitWidth: Kirigami.Units.gridUnit * 2
                                                implicitHeight: implicitWidth
                                                onClicked: reader.prefsEdited({ "reader_theme": modelData.value })
                                                PlasmaComponents3.ToolTip { text: i18n(swatch.modelData.label) }
                                                background: Rectangle {
                                                    radius: width / 2
                                                    color: swatch.modelData.bg || Kirigami.Theme.backgroundColor
                                                    border.width: swatch.current || swatch.visualFocus ? 2 : 1
                                                    border.color: swatch.current || swatch.visualFocus
                                                                  ? Kirigami.Theme.highlightColor
                                                                  : Qt.rgba(Kirigami.Theme.textColor.r,
                                                                            Kirigami.Theme.textColor.g,
                                                                            Kirigami.Theme.textColor.b, 0.3)
                                                }
                                                contentItem: Text {
                                                    text: "Aa"
                                                    color: swatch.modelData.fg || Kirigami.Theme.textColor
                                                    font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.6)
                                                    horizontalAlignment: Text.AlignHCenter
                                                    verticalAlignment: Text.AlignVCenter
                                                }
                                            }
                                        }
                                    }

                                    Kirigami.Separator { Layout.fillWidth: true }

                                    // Fonts in their own face, with a check on the current one.
                                    Repeater {
                                        model: reader.fonts
                                        delegate: PlasmaComponents3.ItemDelegate {
                                            id: fontRow
                                            required property var modelData
                                            readonly property bool current: Typography.isFontSelected(
                                                modelData, reader.prefs.font_family || "", reader.prefs.serif || 0)
                                            Layout.fillWidth: true
                                            text: modelData.family.length > 0 ? modelData.family : i18n(modelData.label)
                                            onClicked: reader.prefsEdited(Typography.patchForFont(modelData))
                                            contentItem: RowLayout {
                                                PlasmaComponents3.Label {
                                                    Layout.fillWidth: true
                                                    text: fontRow.text
                                                    font.family: fontRow.modelData.family.length > 0
                                                                 ? fontRow.modelData.family : Kirigami.Theme.defaultFont.family
                                                    elide: Text.ElideRight
                                                }
                                                Kirigami.Icon {
                                                    visible: fontRow.current
                                                    source: "checkmark"
                                                    implicitWidth: Kirigami.Units.iconSizes.small
                                                    implicitHeight: implicitWidth
                                                }
                                            }
                                        }
                                    }

                                    Kirigami.Separator { Layout.fillWidth: true }

                                    Choice {
                                        label: i18n("Spacing")
                                        options: Typography.SPACING
                                        value: reader.prefs.line_height || 160
                                        prefKey: "line_height"
                                    }
                                    Choice {
                                        label: i18n("Margins")
                                        options: Typography.MARGINS
                                        value: reader.prefs.reader_padding || 100
                                        prefKey: "reader_padding"
                                    }

                                    Kirigami.Separator { Layout.fillWidth: true }

                                    PlasmaComponents3.ItemDelegate {
                                        Layout.fillWidth: true
                                        text: i18n("Reload Full Article")
                                        icon.name: "view-refresh"
                                        enabled: !!reader.article
                                        onClicked: {
                                            lookPanel.close()
                                            reader.reextractRequested()
                                        }
                                    }
                                }
                            }
                        }

                        PlasmaComponents3.ToolButton {
                            visible: !reader.windowed
                            text: i18n("Open in window")
                            icon.name: "window-new"
                            display: AbstractButton.IconOnly
                            onClicked: reader.openWindowRequested()
                            PlasmaComponents3.ToolTip { text: parent.text }
                        }

                        PlasmaComponents3.ToolButton {
                            text: i18n("Open in browser")
                            icon.name: "internet-services"
                            display: AbstractButton.IconOnly
                            enabled: !!reader.article && !!reader.article.url
                            onClicked: reader.openExternal(reader.article.url)
                            PlasmaComponents3.ToolTip { text: parent.text + " (B)" }
                        }
                    }

                    // Reading progress doubles as the toolbar's lower edge.
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 2
                        color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.12)
                        Rectangle {
                            height: parent.height
                            width: parent.width * reader.progress
                            color: Kirigami.Theme.highlightColor
                        }
                    }
                }
            }
        }

        Flickable {
            id: flick
            activeFocusOnTab: true
            Accessible.role: Accessible.Document
            Accessible.name: reader.article ? reader.article.title : i18n("Loading article…")
            Layout.fillWidth: true
            Layout.fillHeight: true
            // The page runs under the sliding toolbar, so hiding it does not move the text.
            Layout.topMargin: reader.windowed ? -toolbarBlock.height : 0
            clip: true
            contentWidth: width
            contentHeight: contentColumn.implicitHeight + Kirigami.Units.gridUnit * 4
                           + (reader.windowed ? toolbarBlock.height : 0)
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
            interactive: !reader.rendering
            onContentYChanged: {
                if (!reader.rendering) {
                    if (contentY < Kirigami.Units.gridUnit * 2 || contentY < reader.savedScrollY)
                        reader.readingDown = false
                    else if (contentY > reader.savedScrollY)
                        reader.readingDown = true
                    progressTimer.restart()
                }
                reader.savedScrollY = contentY
            }
            onContentHeightChanged: if (reader.rendering) settleTimer.restart()

            ColumnLayout {
                id: contentColumn
                x: reader.sidePadding
                y: Kirigami.Units.gridUnit * 1.5 + (reader.windowed ? toolbarBlock.height : 0)
                width: reader.columnWidth
                spacing: Math.round(reader.bodyFontSize * 0.95 * reader.lineHeightPercent / 160)

                // Where the article comes from, above the title.
                RowLayout {
                    Layout.fillWidth: true
                    visible: reader.feedTitle.length > 0
                    spacing: Kirigami.Units.smallSpacing
                    Image {
                        id: sourceIcon
                        visible: status === Image.Ready
                        source: reader.feedIcon
                        sourceSize.width: Math.round(reader.bodyFontSize * 1.05)
                        sourceSize.height: Math.round(reader.bodyFontSize * 1.05)
                        Layout.preferredWidth: Math.round(reader.bodyFontSize * 1.05)
                        Layout.preferredHeight: Math.round(reader.bodyFontSize * 1.05)
                    }
                    Text {
                        Layout.fillWidth: true
                        text: reader.feedTitle
                        color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.7)
                        font.family: Kirigami.Theme.defaultFont.family
                        font.pixelSize: Math.round(reader.bodyFontSize * 0.8)
                        elide: Text.ElideRight
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: reader.article ? reader.article.title : ""
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                    color: reader.readFg
                    font.family: reader.bodyFamily
                    font.pixelSize: Math.round(reader.bodyFontSize * 1.85)
                    font.weight: Font.Bold
                    wrapMode: Text.WordWrap
                }

                Text {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: {
                        if (!reader.article)
                            return ""
                        var parts = []
                        if (reader.article.author)
                            parts.push(reader.article.author)
                        if (reader.article.published)
                            parts.push(Api.longDate(reader.article.published))
                        if (reader.article.word_count)
                            parts.push(Api.readingTime(reader.article.word_count))
                        return parts.join(" · ")
                    }
                    color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.65)
                    font.family: reader.bodyFamily
                    font.pixelSize: Math.round(reader.bodyFontSize * 0.78)
                    wrapMode: Text.WordWrap
                }

                Item { implicitHeight: Kirigami.Units.smallSpacing }

                Repeater {
                    model: reader.article && reader.article.blocks ? reader.article.blocks : []
                    delegate: Loader {
                        property var blockData: modelData
                        Layout.fillWidth: true
                        sourceComponent: reader.componentFor(modelData.type)
                    }
                }

                Text {
                    Layout.fillWidth: true
                    Layout.topMargin: Kirigami.Units.gridUnit
                    visible: text.length > 0
                    text: reader.article && reader.article.extract_state === "failed"
                          ? i18n("Full text could not be extracted — open in browser to read the original.")
                          : reader.article && reader.article.extract_state === "partial"
                            ? i18n("Partial extraction. Open in browser for the complete article.")
                            : ""
                    color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.6)
                    font.family: reader.bodyFamily
                    font.pixelSize: Math.round(reader.bodyFontSize * 0.8)
                    wrapMode: Text.WordWrap
                }

                Item { implicitHeight: Kirigami.Units.gridUnit }
            }
        }
    }

    // Covers the page while it loads or lays out, and swallows wheel and clicks meanwhile.
    Rectangle {
        anchors.fill: parent
        anchors.topMargin: toolbarBlock.height
        visible: reader.rendering
        color: reader.readBg
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            onWheel: (wheel) => wheel.accepted = true
        }
    }

    PlasmaComponents3.BusyIndicator {
        anchors.centerIn: parent
        anchors.verticalCenterOffset: -Kirigami.Units.gridUnit
        visible: (reader.lastItemId > 0 && !reader.article) || reader.rendering
        running: visible
        Accessible.name: i18n("Loading article")
    }

    Text {
        anchors.top: parent.verticalCenter
        anchors.topMargin: Kirigami.Units.gridUnit * 0.4
        anchors.horizontalCenter: parent.horizontalCenter
        // Extraction fetches the page, so this wait is legitimately long on a cold link.
        visible: reader.lastItemId > 0 && !reader.article
        text: i18n("Loading article…")
        color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.6)
        font.pixelSize: Math.round(Kirigami.Units.gridUnit * 0.8)
    }

    // A row of icon toggles for one reader preference, used by the Aa panel.
    component Choice: RowLayout {
        id: choice
        property string label
        property var options: []
        property int value
        property string prefKey
        Layout.fillWidth: true
        PlasmaComponents3.Label {
            Layout.fillWidth: true
            text: choice.label
        }
        Repeater {
            model: choice.options
            delegate: PlasmaComponents3.ToolButton {
                required property var modelData
                text: i18n("%1: %2", choice.label, i18n(modelData.label))
                icon.name: modelData.icon
                display: AbstractButton.IconOnly
                checkable: true
                checked: choice.value === modelData.value
                onClicked: {
                    var patch = {}
                    patch[choice.prefKey] = modelData.value
                    reader.prefsEdited(patch)
                }
                PlasmaComponents3.ToolTip { text: i18n(modelData.label) }
            }
        }
    }

    // ------------------------------------------------------------- block types
    component BlockParagraph: Text {
        readonly property var block: reader.blockFor(parent)
        width: parent ? parent.width : 0
        textFormat: Text.StyledText
        text: Api.runsToStyledText(block.runs, reader.readLink)
        // Without these a screen reader would read the markup.
        Accessible.role: Accessible.Paragraph
        Accessible.name: Api.plainText(block.runs)
        color: reader.readFg
        font.family: reader.bodyFamily
        font.pixelSize: reader.bodyFontSize
        lineHeight: reader.lineHeightPercent / 100
        lineHeightMode: Text.ProportionalHeight
        wrapMode: Text.Wrap
        onLinkActivated: (link) => reader.openExternal(link)
    }

    component BlockHeading: Text {
        readonly property var block: reader.blockFor(parent)
        width: parent ? parent.width : 0
        text: block.text || ""
        textFormat: Text.PlainText
        Accessible.role: Accessible.Heading
        Accessible.name: text
        color: reader.readFg
        font.family: reader.bodyFamily
        font.bold: true
        font.pixelSize: Math.round(reader.bodyFontSize * (block.level <= 2 ? 1.3 : 1.12))
        wrapMode: Text.Wrap
        topPadding: reader.bodyFontSize * 0.4
    }

    component BlockImage: Column {
        readonly property var block: reader.blockFor(parent)
        width: parent ? parent.width : 0
        spacing: Kirigami.Units.smallSpacing / 2

        Rectangle {
            width: parent.width
            // A fixed band. Computing the height from the loaded image resized the column while the
            // reader was scrolled, which moved every paragraph below it and made the scroll bar
            // jump. The image fits inside the band with letterboxing instead.
            implicitHeight: Math.min(Math.round(parent.width * 0.56),
                                     Kirigami.Units.gridUnit * 30)
            color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.07)
            radius: Kirigami.Units.smallSpacing / 2
            clip: true

            Image {
                id: imageItem
                Accessible.role: Accessible.Graphic
                Accessible.name: block.alt || block.caption || i18n("Image without a description")
                anchors.fill: parent
                anchors.margins: 1
                source: block.src || ""
                asynchronous: true
                cache: true
                fillMode: Image.PreserveAspectFit
            }
        }

        Text {
            width: parent.width
            visible: (block.caption || block.alt || "").length > 0
            text: block.caption || block.alt || ""
            color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.55)
            font.family: reader.bodyFamily
            font.pixelSize: Math.round(reader.bodyFontSize * 0.75)
            font.italic: true
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
        }
    }

    component BlockList: ColumnLayout {
        readonly property var block: reader.blockFor(parent)
        spacing: Math.round(reader.bodyFontSize * 0.35)

        Repeater {
            model: block.items || []
            delegate: RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                Text {
                    Layout.alignment: Qt.AlignTop
                    text: block.ordered ? (index + 1) + "." : "•"
                    color: reader.readFg
                    font.family: reader.bodyFamily
                    font.pixelSize: reader.bodyFontSize
                    font.bold: block.ordered
                }

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.StyledText
                    text: Api.runsToStyledText(modelData, reader.readLink)
                    Accessible.role: Accessible.ListItem
                    Accessible.name: Api.plainText(modelData)
                    color: reader.readFg
                    font.family: reader.bodyFamily
                    font.pixelSize: reader.bodyFontSize
                    lineHeight: reader.lineHeightPercent / 100
                    lineHeightMode: Text.ProportionalHeight
                    wrapMode: Text.Wrap
                    onLinkActivated: (link) => reader.openExternal(link)
                }
            }
        }
    }

    component BlockQuote: RowLayout {
        readonly property var block: reader.blockFor(parent)
        spacing: Kirigami.Units.gridUnit * 0.6

        Rectangle {
            Layout.fillHeight: true
            implicitWidth: 3
            color: Kirigami.Theme.highlightColor
            opacity: 0.6
        }

        Text {
            Layout.fillWidth: true
            textFormat: Text.StyledText
            text: Api.runsToStyledText(block.runs, reader.readLink)
            Accessible.role: Accessible.Paragraph
            Accessible.name: Api.plainText(block.runs)
            color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.85)
            font.family: reader.bodyFamily
            font.italic: true
            font.pixelSize: Math.round(reader.bodyFontSize * 1.05)
            lineHeight: reader.lineHeightPercent / 100
            lineHeightMode: Text.ProportionalHeight
            wrapMode: Text.Wrap
            onLinkActivated: (link) => reader.openExternal(link)
        }
    }

    component BlockCode: Rectangle {
        readonly property var block: reader.blockFor(parent)
        width: parent ? parent.width : 0
        implicitHeight: codeText.contentHeight + Kirigami.Units.smallSpacing * 2
        color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.07)
        radius: Kirigami.Units.smallSpacing / 2

        TextEdit {
            id: codeText
            x: Kirigami.Units.smallSpacing
            y: Kirigami.Units.smallSpacing
            width: parent.width - Kirigami.Units.smallSpacing * 2
            height: Math.max(contentHeight, 1)
            text: block.text || ""
            readOnly: true
            selectByMouse: true
            wrapMode: TextEdit.Wrap
            color: reader.readFg
            font.family: "monospace"
            font.pixelSize: Math.round(reader.bodyFontSize * 0.85)
            selectionColor: Kirigami.Theme.highlightColor
        }
    }

    component BlockDivider: Item {
        readonly property var block: reader.blockFor(parent)
        width: parent ? parent.width : 0
        implicitHeight: Math.round(reader.bodyFontSize * 1.6)
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width * 0.35
            height: 1
            color: Qt.rgba(reader.readFg.r, reader.readFg.g, reader.readFg.b, 0.2)
        }
    }

    Component { id: paragraphComponent; BlockParagraph {} }
    Component { id: headingComponent; BlockHeading {} }
    Component { id: imageComponent; BlockImage {} }
    Component { id: listComponent; BlockList {} }
    Component { id: quoteComponent; BlockQuote {} }
    Component { id: codeComponent; BlockCode {} }
    Component { id: dividerComponent; BlockDivider {} }
}
