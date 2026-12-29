# zuray: As-of Joins and Splayed Tables with the 'Rayforce' Engine

Embeds the 'Rayforce' columnar analytics engine
<https://github.com/RayforceDB/rayforce> for work with time-stamped
tables. Data frames are copied into and out of the engine. Tables can be
stored on disk, splayed by column and partitioned by date in the manner
of 'kdb+', then opened with memory mapping and queried without reading
them into R first. Joins include as-of and window joins, for example to
match each trade with the latest quote at or before its time.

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
