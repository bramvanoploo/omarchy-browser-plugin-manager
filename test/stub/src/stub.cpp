// Minimal stand-in for Quickshell's C++ QML modules so plain qmltestrunner
// can compile/instantiate Wizard.qml and BarWatch.qml. Never talks to a
// compositor; IO never fires loaded/exited handlers.
// shortcut: mirrors only the surface Wizard/BarWatch + qs.Ui/Commons touch;
// extend when a new plugin feature pulls in more Quickshell API.
#include <qqmlprivate.h>
#include <QtQml/qqml.h>
#include <QQmlExtensionPlugin>
#include <QQuickWindow>
#include <QQuickItem>
#include <QObject>
#include <QVariantList>
#include <QJSEngine>
#include <QStringList>

// ---------- enum scopes (WlrLayer.Overlay etc.) ----------
class WlrLayer : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("enum scope")
public:
    enum Enum { Background = 0, Bottom = 1, Top = 2, Overlay = 3 };
    Q_ENUM(Enum)
};
class ExclusionMode : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("enum scope")
public:
    enum Enum { Normal = 0, Ignore = 1, Slot = 2 };
    Q_ENUM(Enum)
};
class WlrKeyboardFocus : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("enum scope")
public:
    enum Enum { None = 0, OnDemand = 1, Exclusive = 2 };
    Q_ENUM(Enum)
};
class PopupAdjustment : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("enum scope")
public:
    enum Enum { None = 0, Slide = 1, Stretch = 2 };
    Q_ENUM(Enum)
};
class Edges : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("enum scope")
public:
    enum Enum { Top = 1, Right = 2, Bottom = 4, Left = 8 };
    Q_ENUM(Enum)
};
class FileViewError : public QObject {
    Q_OBJECT
    QML_ELEMENT
    QML_UNCREATABLE("enum scope")
public:
    enum Enum { NoError = 0, FileNotFound = 1, NotAFile = 2, Other = 3 };
    Q_ENUM(Enum)
};

// ---------- attached scopes (QsWindow, WlrLayershell) and group-property
// objects (anchors, anchor — plain Q_PROPERTYs on the windows in real
// quickshell, see quickshell-window.qmltypes) ----------
class QsWindowAttach : public QObject {
    Q_OBJECT
    Q_PROPERTY(QQuickWindow *window READ window NOTIFY windowChanged)
public:
    using QObject::QObject;
    QQuickWindow *window() const { return nullptr; }
signals:
    void windowChanged();
};

class WlrLayershellAttach : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString namespace READ namespace_ WRITE setNamespace NOTIFY namespaceChanged)
    Q_PROPERTY(int layer READ layer WRITE setLayer NOTIFY layerChanged)
    Q_PROPERTY(int keyboardFocus READ keyboardFocus WRITE setKeyboardFocus NOTIFY keyboardFocusChanged)
    Q_PROPERTY(int exclusiveZone READ exclusiveZone WRITE setExclusiveZone NOTIFY exclusiveZoneChanged)
    Q_PROPERTY(QMargins margin READ margin WRITE setMargins NOTIFY marginChanged)
public:
    using QObject::QObject;
    QString namespace_() const { return m_ns; }
    void setNamespace(const QString &v) { m_ns = v; emit namespaceChanged(); }
    int layer() const { return m_layer; }
    void setLayer(int v) { m_layer = v; emit layerChanged(); }
    int keyboardFocus() const { return m_kb; }
    void setKeyboardFocus(int v) { m_kb = v; emit keyboardFocusChanged(); }
    int exclusiveZone() const { return m_zone; }
    void setExclusiveZone(int v) { m_zone = v; emit exclusiveZoneChanged(); }
    QMargins margin() const { return m_margin; }
    void setMargins(const QMargins &v) { m_margin = v; emit marginChanged(); }
signals:
    void namespaceChanged();
    void layerChanged();
    void keyboardFocusChanged();
    void exclusiveZoneChanged();
    void marginChanged();
private:
    QString m_ns;
    int m_layer = 0, m_kb = 0, m_zone = 0;
    QMargins m_margin;
};

// ---------- group-property objects: PanelWindow.anchors / PopupWindow.anchor.
// In real quickshell these are plain Q_PROPERTYs (see quickshell-window.qmltypes),
// which is how `anchors { top: true }` compiles. Attached scopes below.
class StubAnchors : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool top READ top WRITE setTop NOTIFY anchorsChanged)
    Q_PROPERTY(bool bottom READ bottom WRITE setBottom NOTIFY anchorsChanged)
    Q_PROPERTY(bool left READ left WRITE setLeft NOTIFY anchorsChanged)
    Q_PROPERTY(bool right READ right WRITE setRight NOTIFY anchorsChanged)
public:
    explicit StubAnchors(QObject *parent = nullptr) : QObject(parent) {}
    bool top() const { return m_t; }
    bool bottom() const { return m_b; }
    bool left() const { return m_l; }
    bool right() const { return m_r; }
    void setTop(bool v) { m_t = v; emit anchorsChanged(); }
    void setBottom(bool v) { m_b = v; emit anchorsChanged(); }
    void setLeft(bool v) { m_l = v; emit anchorsChanged(); }
    void setRight(bool v) { m_r = v; emit anchorsChanged(); }
signals:
    void anchorsChanged();
private:
    bool m_t = false, m_b = false, m_l = false, m_r = false;
};

class StubAnchorRect : public QObject {
    Q_OBJECT
    Q_PROPERTY(qreal x READ x WRITE setX NOTIFY changed)
    Q_PROPERTY(qreal y READ y WRITE setY NOTIFY changed)
    Q_PROPERTY(qreal width READ width WRITE setWidth NOTIFY changed)
    Q_PROPERTY(qreal height READ height WRITE setHeight NOTIFY changed)
public:
    using QObject::QObject;
    qreal x() const { return m_x; }
    qreal y() const { return m_y; }
    qreal width() const { return m_w; }
    qreal height() const { return m_h; }
    void setX(qreal v) { m_x = v; emit changed(); }
    void setY(qreal v) { m_y = v; emit changed(); }
    void setWidth(qreal v) { m_w = v; emit changed(); }
    void setHeight(qreal v) { m_h = v; emit changed(); }
signals:
    void changed();
private:
    qreal m_x = 0, m_y = 0, m_w = -1, m_h = -1;
};

class StubAnchor : public QObject {
    Q_OBJECT
    Q_PROPERTY(QQuickWindow *window READ window WRITE setWindow NOTIFY windowChanged)
    Q_PROPERTY(int adjustment READ adjustment WRITE setAdjustment NOTIFY adjustmentChanged)
    Q_PROPERTY(int edges READ edges WRITE setEdges NOTIFY edgesChanged)
    Q_PROPERTY(int gravity READ gravity WRITE setGravity NOTIFY gravityChanged)
    Q_PROPERTY(StubAnchorRect *rect READ rect CONSTANT)
public:
    explicit StubAnchor(QObject *parent = nullptr) : QObject(parent), m_rect(new StubAnchorRect(this)) {}
    QQuickWindow *window() const { return m_window; }
    void setWindow(QQuickWindow *v) { m_window = v; emit windowChanged(); }
    int adjustment() const { return m_adjust; }
    void setAdjustment(int v) { m_adjust = v; emit adjustmentChanged(); }
    int edges() const { return m_edges; }
    void setEdges(int v) { m_edges = v; emit edgesChanged(); }
    int gravity() const { return m_gravity; }
    void setGravity(int v) { m_gravity = v; emit gravityChanged(); }
    StubAnchorRect *rect() const { return m_rect; }
signals:
    void windowChanged();
    void adjustmentChanged();
    void edgesChanged();
    void gravityChanged();
    void anchoring(); // fired by real quickshell on reposition; stub never fires
private:
    QQuickWindow *m_window = nullptr;
    int m_adjust = 0, m_edges = 0, m_gravity = 0;
    StubAnchorRect *m_rect;
};

// ---------- windows ----------
class StubPanelWindow : public QQuickWindow {
    Q_OBJECT
    Q_PROPERTY(int exclusionMode READ exclusionMode WRITE setExclusionMode NOTIFY exclusionModeChanged)
    Q_PROPERTY(StubAnchors *anchors READ anchors CONSTANT)
    Q_PROPERTY(qreal implicitWidth READ implicitWidth WRITE setImplicitWidth NOTIFY implicitSizeChanged)
    Q_PROPERTY(qreal implicitHeight READ implicitHeight WRITE setImplicitHeight NOTIFY implicitSizeChanged)
public:
    explicit StubPanelWindow(QWindow *parent = nullptr) : QQuickWindow(parent), m_anchors(new StubAnchors(this)) {}
    int exclusionMode() const { return m_excl; }
    void setExclusionMode(int v) { m_excl = v; emit exclusionModeChanged(); }
    StubAnchors *anchors() const { return m_anchors; }
    qreal implicitWidth() const { return m_iw; }
    qreal implicitHeight() const { return m_ih; }
    void setImplicitWidth(qreal v) { m_iw = v; emit implicitSizeChanged(); }
    void setImplicitHeight(qreal v) { m_ih = v; emit implicitSizeChanged(); }
signals:
    void exclusionModeChanged();
    void implicitSizeChanged();
private:
    int m_excl = 0;
    qreal m_iw = 0, m_ih = 0;
    StubAnchors *m_anchors;
};

class Region : public QObject {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QQuickItem *item READ item WRITE setItem NOTIFY itemChanged)
public:
    using QObject::QObject;
    QQuickItem *item() const { return m_item; }
    void setItem(QQuickItem *v) { m_item = v; emit itemChanged(); }
signals:
    void itemChanged();
private:
    QQuickItem *m_item = nullptr;
};

class StubPopupWindow : public QQuickWindow {
    Q_OBJECT
    Q_PROPERTY(Region *mask READ mask WRITE setMask NOTIFY maskChanged)
    Q_PROPERTY(StubAnchor *anchor READ anchor CONSTANT)
    Q_PROPERTY(qreal implicitWidth READ implicitWidth WRITE setImplicitWidth NOTIFY implicitSizeChanged)
    Q_PROPERTY(qreal implicitHeight READ implicitHeight WRITE setImplicitHeight NOTIFY implicitSizeChanged)
public:
    explicit StubPopupWindow(QWindow *parent = nullptr) : QQuickWindow(parent), m_anchor(new StubAnchor(this)) {}
    Region *mask() const { return m_mask; }
    void setMask(Region *v) { m_mask = v; emit maskChanged(); }
    StubAnchor *anchor() const { return m_anchor; }
    qreal implicitWidth() const { return m_iw; }
    qreal implicitHeight() const { return m_ih; }
    void setImplicitWidth(qreal v) { m_iw = v; emit implicitSizeChanged(); }
    void setImplicitHeight(qreal v) { m_ih = v; emit implicitSizeChanged(); }
signals:
    void maskChanged();
    void implicitSizeChanged();
private:
    Region *m_mask = nullptr;
    qreal m_iw = 0, m_ih = 0;
    StubAnchor *m_anchor;
};

// ---------- singletons ----------
class QuickshellRoot : public QObject {
    Q_OBJECT
    QML_NAMED_ELEMENT(Quickshell)
    QML_SINGLETON
    Q_PROPERTY(QVariantList screens READ screens CONSTANT)
public:
    using QObject::QObject;
    QVariantList screens() const { return {}; }
    Q_INVOKABLE QString env(const QString &name) const { return qEnvironmentVariable(name.toUtf8().constData()); }
    Q_INVOKABLE void execDetached(const QVariantList &argv) const { Q_UNUSED(argv); }
    Q_INVOKABLE void execDetachedAsync(const QVariantList &argv) const { Q_UNUSED(argv); }
};

// ---------- plugin ----------
template <typename T>
static QObject *attachCreate(QObject *target) { return new T(target); }

class QuickshellStubPlugin : public QQmlExtensionPlugin {
    Q_OBJECT
    Q_PLUGIN_METADATA(IID QQmlExtensionInterface_iid)
public:
    void registerTypes(const char *) override {
        static bool once = false;
        if (once) return;
        once = true;

        qmlRegisterType<StubPanelWindow>("Quickshell", 1, 0, "PanelWindow");
        qmlRegisterType<StubPopupWindow>("Quickshell", 1, 0, "PopupWindow");

        // Attached scopes: entry name = QML scope name; metaObject = attaching base.
        struct AttachedEntry {
            const char *uri;
            const char *name;
            const QMetaObject *attaching;
            const QMetaObject *attached;
            QObject *(*create)(QObject *);
        };
        const AttachedEntry attached[] = {
            { "Quickshell", "QsWindow", &QQuickItem::staticMetaObject, &QsWindowAttach::staticMetaObject, attachCreate<QsWindowAttach> },
            { "Quickshell.Wayland", "WlrLayershell", &QQuickWindow::staticMetaObject, &WlrLayershellAttach::staticMetaObject, attachCreate<WlrLayershellAttach> },
        };
        for (const auto &e : attached) {
            QQmlPrivate::RegisterType t{};
            t.structVersion = QQmlPrivate::RegisterType::CreationMethod;
            t.uri = e.uri;
            t.version = QTypeRevision::fromVersion(1, 0);
            t.elementName = e.name;
            t.metaObject = e.attaching;
            t.attachedPropertiesFunction = e.create;
            t.attachedPropertiesMetaObject = e.attached;
            t.noCreationReason = QStringLiteral("attached type");
            QQmlPrivate::qmlregister(QQmlPrivate::TypeRegistration, &t);
        }

        qmlRegisterTypesAndRevisions<Region, PopupAdjustment, Edges, QuickshellRoot>("Quickshell", 1, nullptr);
        qmlRegisterTypesAndRevisions<WlrLayer, ExclusionMode, WlrKeyboardFocus>("Quickshell.Wayland", 1, nullptr);
        qmlRegisterTypesAndRevisions<FileViewError>("Quickshell.Io", 1, nullptr);

        qmlRegisterSingletonType("Quickshell.Io", 1, 0, "IpcRegistry",
            [](QQmlEngine *, QJSEngine *engine) -> QJSValue {
                return engine->evaluate("({ register: function(h){}, unregister: function(h){} })");
            });
    }
};

#include "stub.moc"
