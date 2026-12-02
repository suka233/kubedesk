ObjC.import("AppKit");

function run(argv) {
    const [message, title, denyTitle, serializedButtons] = argv;
    const buttons = JSON.parse(serializedButtons);
    const app = $.NSApplication.sharedApplication;
    app.setActivationPolicy(Number($.NSApplicationActivationPolicyAccessory));

    const alert = $.NSAlert.alloc.init;
    alert.setMessageText($(title));
    alert.setInformativeText($(message));
    alert.setIcon($.NSImage.imageNamed($.NSImageNameCaution));
    const deny = alert.addButtonWithTitle($(denyTitle));
    const [initiallyEnabled, initialLabel] = buttons[0];
    const allow = alert.addButtonWithTitle($(initialLabel));
    allow.setEnabled(initiallyEnabled);

    alert.layout;
    const window = alert.window;
    deny.setKeyEquivalent($("\u001b"));
    app.activateIgnoringOtherApps(true);

    const clock = $.NSProcessInfo.processInfo;
    let started;
    let step = 0;
    ObjC.registerSubclass({
        name: "ConsentCountdown",
        superclass: "NSObject",
        methods: {
            "update:": {
                types: ["void", ["id"]],
                implementation: function () {
                    const now = clock.systemUptime;
                    if (!window.isVisible || now >= deadline) {
                        app.stopModal;
                        return;
                    }
                    if (started === undefined) {
                        // The first tick with the alert onscreen starts the countdown.
                        started = now;
                    }
                    const elapsed = Math.floor(now - started);
                    const nextStep = Math.min(elapsed, buttons.length - 1);
                    if (nextStep !== step) {
                        step = nextStep;
                        const [enabled, label] = buttons[step];
                        allow.setTitle($(label));
                        allow.setEnabled(enabled);
                    }
                },
            },
        },
    });
    const timer = $.NSTimer.timerWithTimeIntervalTargetSelectorUserInfoRepeats(
        0.05, $.ConsentCountdown.alloc.init, "update:", null, true
    );
    $.NSRunLoop.currentRunLoop.addTimerForMode(timer, $.NSModalPanelRunLoopMode);
    const deadline = clock.systemUptime + 40;
    let response;
    try {
        response = Number(alert.runModal);
    } finally {
        timer.invalidate;
    }
    const approved = response === Number($.NSAlertSecondButtonReturn)
        && buttons[step][0]
        && clock.systemUptime < deadline;
    return approved ? "allow" : "deny";
}
