# a table prints as the engine shows it

    Code
      ray_table(data.frame(sym = c("AAPL", NA), price = c(187.2, NA), day = as.Date(c(
        "2024-02-29", NA))))
    Output
      <zuray table>
      ┌──────┬───────┬──────────────────────┐
      │ sym  │ price │         day          │
      │ SYM  │  F64  │         DATE         │
      ├──────┼───────┼──────────────────────┤
      │ AAPL │ 187.2 │ 2024.02.29           │
      │ '    │ 0Nf   │ 0Nd                  │
      ├──────┴───────┴──────────────────────┤
      │ 2 rows (2 shown) 3 columns (3 shown)│
      └─────────────────────────────────────┘

