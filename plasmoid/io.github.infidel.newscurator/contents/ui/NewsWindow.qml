import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3

// The widget in a normal window. It belongs to the applet instance, so it needs no second process,
// no handover and no probe.
Window {
    id: window

    required property var applet

    title: applet.readerOpen && applet.article ? applet.article.title : i18n("News Curator")
    color: Kirigami.Theme.backgroundColor
    minimumWidth: Kirigami.Units.gridUnit * 24
    minimumHeight: Kirigami.Units.gridUnit * 16
    // Without this Qt ties the window to the panel: always on top of it, and no task bar entry.
    transientParent: null

    onClosing: applet.closeWindow()

    Shortcut {
        sequences: [StandardKey.Close]
        onActivated: window.close()
    }

    // The spinner paints first, then the interface loads in one go, about 0.75 s. An asynchronous
    // Loader took 8 s for the same view: Qt gives it only a slice of each frame.
    readonly property bool ready: viewLoader.status === Loader.Ready && !coverMinimum.running

    Loader {
        id: viewLoader
        anchors.fill: parent
        focus: true
        active: false
        sourceComponent: MainView {
            applet: window.applet
            windowed: true
        }
        onStatusChanged: {
            if (status !== Loader.Error)
                return
            window.applet.showNotice(i18n("Could not open a window"))
            Qt.callLater(window.applet.closeWindow)
        }
    }

    onFrameSwapped: if (!viewLoader.active && !loadDelay.running) loadDelay.start()
    // A few frames, so the spinner is on the screen before the load blocks this thread.
    Timer { id: loadDelay; interval: 80; onTriggered: viewLoader.active = true }
    // A window that is not painted yet, for example on another desktop, loads all the same.
    Timer { interval: 1000; running: !viewLoader.active; onTriggered: viewLoader.active = true }

    // Long enough to be read as a transition and not as a flash.
    Timer { id: coverMinimum; interval: 350; running: true }

    Rectangle {
        id: cover
        anchors.fill: parent
        color: Kirigami.Theme.backgroundColor
        opacity: window.ready ? 0 : 1
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: Kirigami.Units.longDuration } }
        Accessible.role: Accessible.AlertMessage
        Accessible.name: loadingText.text

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onWheel: (wheel) => wheel.accepted = true
        }
        ColumnLayout {
            anchors.centerIn: parent
            spacing: Kirigami.Units.largeSpacing
            PlasmaComponents3.BusyIndicator {
                Layout.alignment: Qt.AlignHCenter
                running: cover.visible
                implicitWidth: Kirigami.Units.iconSizes.large
                implicitHeight: implicitWidth
            }
            PlasmaComponents3.Label {
                id: loadingText
                Layout.alignment: Qt.AlignHCenter
                text: i18n("Opening the window…")
                opacity: 0.7
            }
        }
    }
}
