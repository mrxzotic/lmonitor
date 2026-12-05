import Darwin
import LMonitorCore

// Prevent broken child pipes from terminating the menu bar agent.
signal(SIGPIPE, SIG_IGN)

MainActor.assumeIsolated {
    LMonitorEntry.run()
}
