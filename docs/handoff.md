# Current handoff

Replace this snapshot after a non-trivial task or interruption; Git holds history.
Verify the checkout before relying on it. Keep personal data out.

- **Task:** unify playback-failure recovery behind Retry/Cancel.
- **Completed:** explicit Retry tries the saved source, then enters the existing bounded source-refresh flow if preparation or startup fails. Wait for player dismissal before startup-failure recovery. Clear recovery after actual playback, cancellation or dismissal so later errors cannot silently loop. Keep proactive Refresh in list swipe actions.
- **Verification:** four regression-first tests cover ordinary failure vs explicit retry, successful startup, startup-failure handoff and late failure after cancellation. All 162 tests passed; final app build and installation/launch to Nagi Online QA passed.
- **Limits:** no real-site or real-device UX acceptance this task; sources needing webpage interaction still use the existing manual fallback.
- **Next:** user acceptance in Nagi Online QA. No push requested.
