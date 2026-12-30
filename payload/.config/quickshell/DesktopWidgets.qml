import "."
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

Item {
    id: root

    property var api
    required property var widgetPreferences

    property var stats: ({})
    Process {
        running: root.widgets.some(w => w.metric && root.onDesktop(w.key))
        command: ["/usr/bin/python3", Quickshell.shellDir+"/scripts/resources.py", "--widgets"]
        stdout: SplitParser {
            onRead: line => {
                const sample = JSON.parse(line)
                const history = (root.stats.history || Array(41).fill([0,0,0])).slice(1)
                history.push([sample.cpu,sample.down,sample.up])
                sample.history = history
                sample.peak = Math.max(1,...history.map(p => p[1]+p[2]))
                root.stats = sample
            }
        }
        onExited: root.stats = ({})
    }

    property var tiledMargins: ({})
    Process {
        running: root.widgets.some(w => root.onDesktop(w.key))
        command: ["python3", "-S", Quickshell.shellDir+"/scripts/widget_space.py"]
        stdout: SplitParser { onRead: line => root.tiledMargins=JSON.parse(line) }
    }
    function onDesktop(key) {
        return widgetPreferences[key]
    }

    Component { id: weatherCard; DesktopWeatherCard {} }
    Component { id: mediaCard; DesktopMediaCard {} }
    Component {
        id: clockCard
        DesktopClockToggles { showQuickActions: false }
    }
    Component {
        id: actionsCard
        DesktopClockToggles { api: root.api; showClock: false }
    }

    Component { id: memoryCard; DesktopMetricCard { kind: "memory"; stats: root.stats; api: root.api } }
    Component { id: cpuCard; DesktopMetricCard { kind: "cpu"; stats: root.stats; api: root.api } }
    Component { id: storageCard; DesktopMetricCard { kind: "storage"; stats: root.stats; api: root.api } }
    Component { id: trafficCard; DesktopMetricCard { kind: "traffic"; stats: root.stats; api: root.api } }
    readonly property var widgets: [
        { key: "weather", title: "Погода", icon: "\uf0c2", body: weatherCard },
        { key: "media", title: "Плеер", icon: "\uf001", body: mediaCard },
        { key: "clock", title: "Часы и дата", icon: "\uf017", body: clockCard },
        { key: "quickActions", title: "Быстрые действия", icon: "\uf1de", body: actionsCard },
        { key: "memory", title: "Оперативная память", icon: "\uf538", body: memoryCard, metric: true },
        { key: "cpu", title: "Процессор", icon: "\uf2db", body: cpuCard, metric: true },
        { key: "storage", title: "Диск", icon: "\uf0a0", body: storageCard, metric: true },
        { key: "traffic", title: "Сеть", icon: "\uf0ec", body: trafficCard, metric: true }
    ]

    Variants {
        model: Quickshell.screens
        PanelWindow {
            id: panel
            required property var modelData
            screen: modelData
            visible: root.widgets.some(w => root.onDesktop(w.key))
            anchors { top: true; bottom: true; left: true; right: true }
            exclusiveZone: -1
            color: "transparent"
            WlrLayershell.namespace: "quickshell-desktop-widgets"
            WlrLayershell.layer: WlrLayer.Bottom
            mask: Region {
                Region { item: weather }
                Region { item: media }
                Region { item: clockSlot }
                Region { item: actions }
                Region { item: trafficSlot }
                Region { item: storageSlot }
                Region { item: cpuSlot }
                Region { item: memorySlot }
            }

            Item {
                id: desk
                anchors.fill: parent
                readonly property var slotsList: [weather, media, clockSlot, actions, trafficSlot, storageSlot, cpuSlot, memorySlot]
                readonly property var layouts: JSON.parse(root.widgetPreferences.widgetLayout || "{}")
                readonly property var positions: layouts[panel.modelData.name] || ({})
                property var moving: null
                property var target: null
                property real dragX: 0
                property real dragY: 0
                property point offset
                property point origin

                readonly property int gap: 10
                // Keep the 50% scrolling column clear even before the first geometry update.
                readonly property var margins: root.tiledMargins[panel.modelData.name] || null
                readonly property int standardSide: Math.floor(width / 4)
                function spaceFor(right) {
                    if (!margins) return standardSide
                    const available=margins[right ? 1 : 0]
                    // A second column or a fullscreen app may occupy the entire side.
                    return available >= 100 ? available : standardSide
                }
                readonly property var fitted: {
                    const result={}
                    if (!width || !height) return result
                    for (const right of [false,true]) {
                        const group=slotsList.filter(s=>s && s.active && s.rightSide===right)
                            .sort((a,b)=>a.preferredY-b.preferredY)
                        if (!group.length) continue
                        const total=group.reduce((n,s)=>n+s.naturalHeight,0)
                        const maxScale=(height-82-gap*(group.length-1)-group.length+1)/Math.max(total,1)
                        const sideSpace=spaceFor(right)
                        const limit=Math.max(1,sideSpace-32)
                        let y=64, previous=null
                        for (const s of group) {
                            const k=Math.max(.1,Math.min(1,maxScale,limit/s.naturalWidth))
                            const w=Math.min(limit,Math.ceil(s.naturalWidth*k)), h=Math.ceil(s.naturalHeight*k)
                            const anchor=s.saved ? s.saved.x : (right ? width-w-18 : 18)
                            let x=limitX({width:w},anchor)
                            if (right && (!s.saved || s.saved.right || Math.abs(anchor+s.naturalWidth-width)<32))
                                x=width-w-18
                            if (margins) x=right ? Math.max(x,width-sideSpace+14) : Math.min(x,sideSpace-14-w)
                            const stacked=previous && Math.abs(s.preferredY-previous.preferredY-previous.naturalHeight-gap)<=2
                            const top=stacked ? y : Math.max(y,s.preferredY)
                            previous=s
                            result[s.info.key]={x:x,y:top,w:w,h:h,k:k}
                            y=top+h+gap
                        }
                        let bottom=height-18
                        for (const s of group.reverse()) {
                            const r=result[s.info.key]
                            r.y=Math.min(r.y,bottom-r.h)
                            bottom=r.y-gap
                        }
                    }
                    return result
                }
                readonly property int snapRange: 14
                property int guideX: -1
                property int guideY: -1
                Rectangle {
                    visible: desk.moving !== null && desk.guideX >= 0
                    x: desk.guideX; y: 52; width: 1; height: parent.height-52
                    color: Theme.accent; opacity: 0.8; z: 3
                }
                Rectangle {
                    visible: desk.moving !== null && desk.guideY >= 0
                    x: 0; y: desk.guideY; width: parent.width; height: 1
                    color: Theme.accent; opacity: 0.8; z: 3
                }
                function limitX(s,x) { return Math.round(Math.max(0,Math.min(width-s.width,x))) }
                function limitY(s,y) { return Math.round(Math.max(0,Math.min(height-s.height,Math.max(52,y)))) }
                function begin(s,p) {
                    origin=Qt.point(s.x,s.y)
                    offset=Qt.point(p.x-s.x,p.y-s.y)
                    dragX=s.x
                    dragY=s.y
                    guideX=guideY=-1
                    moving=s
                }
                onMovingChanged: if (!moving) target=null
                function move(p) {
                    if (!moving) return
                    target=slotsList.find(s => s!==moving && s.active &&
                        p.x>=s.x && p.x<s.x+s.width && p.y>=s.y && p.y<s.y+s.height) || null
                    const a=moving
                    const x=limitX(a,p.x-offset.x), y=limitY(a,p.y-offset.y)
                    let dx=snapRange+1, dy=snapRange+1
                    dragX=x
                    dragY=y
                    guideX=guideY=-1
                    if (target) return
                    function alignX(value,line) {
                        const d=Math.abs(value-x)
                        if (d<dx && limitX(a,value)===value) {
                            dx=d; dragX=value; guideX=line
                        }
                    }
                    function alignY(value,line) {
                        const d=Math.abs(value-y)
                        if (d<dy && limitY(a,value)===value) {
                            dy=d; dragY=value; guideY=line
                        }
                    }
                    for (const r of slotsList) {
                        if (r===a || !r.active) continue
                        const right=r.x+r.width, bottom=r.y+r.height
                        alignX(r.x,r.x)
                        alignX(right-a.width,right)
                        alignY(r.y,r.y)
                        alignY(bottom-a.height,bottom)
                        if (y+a.height>=r.y-snapRange && y<=bottom+snapRange) {
                            alignX(right+gap,right+gap)
                            alignX(r.x-gap-a.width,r.x-gap)
                        }
                        if (x+a.width>=r.x-snapRange && x<=right+snapRange) {
                            alignY(bottom+gap,bottom+gap)
                            alignY(r.y-gap-a.height,r.y-gap)
                        }
                    }
                }
                function drop(p) {
                    if (!moving) return
                    if (Math.hypot(p.x-offset.x-origin.x,p.y-offset.y-origin.y)<3) {
                        moving=null
                        return
                    }
                    move(p)
                    const a=moving, b=target
                    const next=Object.assign({},positions)
                    const placed=[]
                    function place(s,x,y) {
                        // Prefer the nearest free position if different card sizes collide.
                        const xs=[x,0,width-s.width], ys=[y,52,height-s.height]
                        for (const r of placed) {
                            xs.push(r.x+r.w+gap,r.x-s.width-gap)
                            ys.push(r.y+r.h+gap,r.y-s.height-gap)
                        }
                        let best=Infinity, pos={x:limitX(s,x),y:limitY(s,y)}
                        for (const xx of xs) for (const yy of ys) {
                            const u=limitX(s,xx), v=limitY(s,yy)
                            const cost=(u-x)**2+(v-y)**2
                            if (cost>=best || placed.some(r => u<r.x+r.w && u+s.width>r.x &&
                                v<r.y+r.h && v+s.height>r.y)) continue
                            best=cost
                            pos={x:u,y:v}
                        }
                        if (pos.x+s.width>=width-30) pos.right=true
                        next[s.info.key]=pos
                        placed.push({x:pos.x,y:pos.y,w:s.width,h:s.height})
                    }
                    if (b) {
                        const ax=b.x+b.width>width-30 ? b.x+b.width-a.width : b.x
                        const bx=origin.x+a.width>width-30 ? origin.x+a.width-b.width : origin.x
                        if (origin.y<b.y) {
                            place(b,bx,origin.y)
                            place(a,ax,b.y)
                        } else {
                            place(a,ax,b.y)
                            place(b,bx,origin.y)
                        }
                    }
                    for (const s of slotsList) {
                        if (!s.active || s===a || s===b) continue
                        place(s,s.x,s.y)
                        // Temporary scaling must not overwrite the other saved anchors.
                        if (margins && s.saved) next[s.info.key]=s.saved
                    }
                    if (!b) place(a,dragX,dragY)
                    const all=Object.assign({},layouts)
                    all[panel.modelData.name]=next
                    root.widgetPreferences.widgetLayout=JSON.stringify(all)
                    moving=null
                    root.widgetPreferences.sync()
                }
                DesktopWidgetSlot {
                    id: weather
                    board: desk; info: root.widgets[0]; shown: root.onDesktop(info.key)
                    initialX: 18; initialY: 64
                }
                DesktopWidgetSlot {
                    id: media
                    board: desk; info: root.widgets[1]; shown: root.onDesktop(info.key)
                    initialX: 18; initialY: 64+(weather.active ? 1 : 0)
                }
                DesktopWidgetSlot {
                    id: clockSlot
                    board: desk; info: root.widgets[2]; shown: root.onDesktop(info.key)
                    initialX: desk.width-naturalWidth-18; initialY: 64
                }
                DesktopWidgetSlot {
                    id: actions
                    board: desk; info: root.widgets[3]; shown: root.onDesktop(info.key)
                    initialX: desk.width-naturalWidth-18; initialY: 64+(clockSlot.active ? 1 : 0)
                }
                DesktopWidgetSlot {
                    id: memorySlot
                    board: desk; info: root.widgets[4]; shown: root.onDesktop(info.key)
                    initialX: desk.width-naturalWidth-18; initialY: 66
                }
                DesktopWidgetSlot {
                    id: cpuSlot
                    board: desk; info: root.widgets[5]; shown: root.onDesktop(info.key)
                    initialX: desk.width-naturalWidth-18; initialY: 67
                }
                DesktopWidgetSlot {
                    id: storageSlot
                    board: desk; info: root.widgets[6]; shown: root.onDesktop(info.key)
                    initialX: desk.width-naturalWidth-18; initialY: 68
                }
                DesktopWidgetSlot {
                    id: trafficSlot
                    board: desk; info: root.widgets[7]; shown: root.onDesktop(info.key)
                    initialX: desk.width-naturalWidth-18; initialY: 69
                }
            }
        }
    }
}
