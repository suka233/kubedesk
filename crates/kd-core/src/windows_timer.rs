const SESSION_PERIOD_MS: u32 = 1;

#[link(name = "winmm")]
unsafe extern "system" {
    fn timeBeginPeriod(period: u32) -> u32;
    fn timeEndPeriod(period: u32) -> u32;
}

pub(super) struct Resolution;

impl Resolution {
    pub(super) fn request() -> Option<Self> {
        // SAFETY: WinMM accepts a period in milliseconds and keeps a count of
        // matching requests. Drop balances each successful request.
        let result = unsafe { timeBeginPeriod(SESSION_PERIOD_MS) };
        if result == 0 {
            Some(Self)
        } else {
            tracing::debug!(result, "could not request Windows session timer resolution");
            None
        }
    }
}

impl Drop for Resolution {
    fn drop(&mut self) {
        // SAFETY: a matching request succeeded before the guard was created.
        unsafe { timeEndPeriod(SESSION_PERIOD_MS) };
    }
}
