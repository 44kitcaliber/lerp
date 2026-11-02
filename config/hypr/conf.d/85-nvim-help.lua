-- Floating, centered 1100x760 window rule for the bin/nvim-help popup (title "nvim-help").
hl.window_rule({ match = { title = "^nvim-help$" }, float = true })
hl.window_rule({ match = { title = "^nvim-help$" }, size = "1100 760" })
hl.window_rule({ match = { title = "^nvim-help$" }, center = true })
