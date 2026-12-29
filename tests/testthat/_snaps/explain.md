# a query and its text print as Rayfall with the names it stands for

    Code
      ray_explain(rt)
    Output
      ; t: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      ; result: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      (xcol t [c1 c2 c3 c4])
    Code
      print(q)
    Output
      <zuray query>
      ; t: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      ; result: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      ; v1 = structure(1767605400, class = c("POSIXct", "POSIXt"), tzone = "UTC")
      (select {from: (xcol t [c1 c2 c3 c4])
               where: (and (and (>= c3 75i) (not (nil? c2))) (> c4 v1))})
    Code
      ray_explain(ray_select(q, Symbol, big = Qty > 1000L))
    Output
      ; t: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      ; result: c1 Symbol, c5 big
      ; v1 = structure(1767605400, class = c("POSIXct", "POSIXt"), tzone = "UTC")
      (select {from: (xcol t [c1 c2 c3 c4])
               where: (and (and (>= c3 75i) (not (nil? c2))) (> c4 v1))
               c1: c1
               c5: ((fn [y n] (as 'I32 (/ y (or y n)))) (> c3 1000i) (and (not (nil? c3)) (<= c3 1000i)))})
    Code
      ray_explain(ray_arrange(rt, Symbol, desc(Qty)))
    Output
      ; t: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      ; result: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      (xcols (select {from: (xcol t [c1 c2 c3 c4])
                      c1: c1
                      c2: c2
                      c3: c3
                      c4: c4
                      k1: (nil? c1)
                      asc: k1
                      asc: c1
                      desc: c3}) [c1 c2 c3 c4])
    Code
      ray_explain(ray_filter(rt, Qty %in% many))
    Output
      ; t: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      ; result: c1 Symbol, c2 a\nb, c3 Qty, c4 Time
      ; v1 = (not shown: length 201)
      (select {from: (xcol t [c1 c2 c3 c4])
               where: (in c3 v1)})

