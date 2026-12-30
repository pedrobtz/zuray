# Package index

## Data in and out

Copy a data frame into the engine and back, and run a query.

- [`ray_table()`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
  [`as.data.frame(`*`<zuray_table>`*`)`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
  [`as_tibble(`*`<zuray_table>`*`)`](https://pedrobtz.github.io/zuray/reference/ray_table.md)
  : Data frames in the engine
- [`ray_collect()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
  [`ray_explain()`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
  [`as.data.frame(`*`<zuray_query>`*`)`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
  [`as_tibble(`*`<zuray_query>`*`)`](https://pedrobtz.github.io/zuray/reference/ray_collect.md)
  : Run a query, or see it

## Rows and columns

- [`ray_filter()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  [`ray_select()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  [`ray_arrange()`](https://pedrobtz.github.io/zuray/reference/ray_filter.md)
  : Choose rows, columns and their order

## Groups

- [`ray_group()`](https://pedrobtz.github.io/zuray/reference/ray_group.md)
  : Aggregate groups of rows
- [`ray_pivot()`](https://pedrobtz.github.io/zuray/reference/ray_pivot.md)
  : Put groups side by side

## Joins

- [`ray_asof_join()`](https://pedrobtz.github.io/zuray/reference/ray_asof_join.md)
  : Match each row to the latest earlier one
- [`ray_window_join()`](https://pedrobtz.github.io/zuray/reference/ray_window_join.md)
  : Aggregate the rows around a time
- [`ray_join()`](https://pedrobtz.github.io/zuray/reference/ray_join.md)
  : Join two tables

## Tables on disk

- [`ray_write_splayed()`](https://pedrobtz.github.io/zuray/reference/ray_write_splayed.md)
  : Write a table to disk
- [`ray_open()`](https://pedrobtz.github.io/zuray/reference/ray_open.md)
  : Open a table on disk

## The engine

Run its own language, set its threads, and handle its errors.

- [`ray_eval()`](https://pedrobtz.github.io/zuray/reference/ray_eval.md)
  : Run Rayfall source
- [`ray_runtime_info()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md)
  [`ray_set_threads()`](https://pedrobtz.github.io/zuray/reference/ray_runtime_info.md)
  : The engine: its version, threads and memory
- [`zuray-conditions`](https://pedrobtz.github.io/zuray/reference/zuray-conditions.md)
  : Conditions zuray signals
