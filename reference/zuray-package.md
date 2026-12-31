# zuray: Interface to the 'Rayforce' Columnar Database

'Rayforce' <https://rayforcedb.com/> is a high-performance columnar
database designed for analytics and data operations. Its core is written
in pure C and combines columnar storage with vectorized execution, for
time series and other large tables. This package provides bindings to
the C engine, which is included. Functions that can be chained filter,
sort, group, join and reshape data frames and tables stored on disk.
Joins by time match each row to the latest earlier one, such as a trade
to its last quote, or summarise the rows in a time window around it.

## See also

Useful links:

- <https://pedrobtz.github.io/zuray/>

- <https://github.com/pedrobtz/zuray>

- Report bugs at <https://github.com/pedrobtz/zuray/issues>

## Author

**Maintainer**: Pedro Baltazar <pedrobtz@gmail.com> \[copyright holder\]

Authors:

- Pedro Baltazar <pedrobtz@gmail.com> \[copyright holder\]

Other contributors:

- Anton Kundenko (Copyright holder of the 'Rayforce' engine) \[copyright
  holder\]

- Wang Yi (Author of wyhash, on which src/vendor/rayforce/src/ops/hash.h
  is based) \[contributor\]
