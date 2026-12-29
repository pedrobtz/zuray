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

---

    Code
      ray_explain(grouped)
    Output
      ; t: c1 sym, c2 side, c3 qty, c4 price
      ; result: c1 sym, c5 qty, c6 mean
      (select {from: (select {from: (xcol t [c1 c2 c3 c4])
                              by: {c1: c1}
                              a1: (sum (nil? c3))
                              a2: (sum c3)
                              a3: (sum (nil? c4))
                              a4: (avg c4)})
               c1: c1
               c5: (if (== a1 0) a2 0Nl)
               c6: (if (== a3 0) a4 0Nf)})
    Code
      ray_explain(joined)
    Output
      ; t: c1 sym, c2 side, c3 qty, c4 price
      ; t2: c1 sym, c2 name
      ; result: c1 sym, c2 side, c3 qty, c4 price, c5 name
      (select {from: (left-join (xcol t [c1 c2 c3 c4]) (xcol t2 [c1 c5]) [c1])
               c1: c1
               c2: c2
               c3: c3
               c4: c4
               c5: c5})
    Code
      ray_explain(ray_pivot(small, "sym", "side", "price", max))
    Output
      ; t: c1 sym, c2 side, c3 qty, c4 price
      ; result: c1 sym, c6 b
      (select {from: ((fn [x] (pivot (inner-join x (select {from: (xcols (select {from: (select {from: (select {from: x
                                                                                                                by: {c2: c2}
                                                                                                                a1: (count c1)})
                                                                                                 c2: c2})
                                                                                  c2: c2
                                                                                  k1: (nil? c2)
                                                                                  asc: k1
                                                                                  asc: c2}) [c2])
                                                            c2: c2
                                                            p: [c6]}) [c2]) [c1] 'p 'c5 first))
                      (select {from: (select {from: (xcol t [c1 c2 c3 c4])
                                              by: {c1: c1
                                                   c2: c2}
                                              a1: (sum (nil? c4))
                                              a2: (max c4)})
                               c1: c1
                               c2: c2
                               c5: (if (== a1 0) a2 0Nf)}))
               c1: c1
               c6: c6})
    Code
      ray_explain(ray_pivot(small, "sym", "side", "qty", sum))
    Output
      ; t: c1 sym, c2 side, c3 qty, c4 price
      ; result: c1 sym, c6 b
      (select {from: ((fn [x] (pivot ((fn [y] (union-all (select {from: y
                                                                  c1: c1
                                                                  p: p
                                                                  v: c5})
                                                         (select {from: y
                                                                  c1: c1
                                                                  p: z
                                                                  v: (if true 0 0)})))
                                      (inner-join x (select {from: (xcols (select {from: (select {from: (select {from: x
                                                                                                                 by: {c2: c2}
                                                                                                                 a1: (count c1)})
                                                                                                  c2: c2})
                                                                                   c2: c2
                                                                                   k1: (nil? c2)
                                                                                   asc: k1
                                                                                   asc: c2}) [c2])
                                                             c2: c2
                                                             p: [c6]
                                                             z: [n6]}) [c2])) [c1] 'p 'v first))
                      (select {from: (select {from: (xcol t [c1 c2 c3 c4])
                                              by: {c1: c1
                                                   c2: c2}
                                              a1: (sum (nil? c3))
                                              a2: (sum c3)})
                               c1: c1
                               c2: c2
                               c5: (if (== a1 0) a2 0Nl)}))
               c1: c1
               c6: (if (and (nil? c6) (nil? n6)) 0 c6)})

---

    Code
      ray_explain(ray_asof_join(small, ray_select(names, sym, qty = 1L), "sym", "qty"))
    Output
      ; t: c1 sym, c2 side, c3 qty, c4 price
      ; t2: c1 sym, c2 name
      ; result: c1 sym, c2 side, c3 qty, c4 price
      (select {from: ((fn [y] (asof-join [c1 k2] (select {from: (xcol t [c1 c2 c3 c4])
                                                          k2: (as 'I64 c3)
                                                          c1: c1
                                                          c2: c2
                                                          c3: c3
                                                          c4: c4})
                                         (if (>= (min (deltas (as 'I64 (at y 'k2)))) 0) y (xasc y ['c1 'k2]))))
                      (select {from: (xcol (select {from: (xcol t2 [c1 c2])
                                                    c1: c1
                                                    c3: (if true 1i 1i)}) [c1 c3])
                               k2: (as 'I64 c3)
                               c1: c1}))
               c1: c1
               c2: c2
               c3: c3
               c4: c4})
    Code
      ray_explain(near)
    Output
      ; t: c1 sym, c2 side, c3 qty, c4 price
      ; result: c1 sym, c2 side, c3 qty, c4 price, c5 low
      ((fn [x y] (select {from: (window-join1 [k1 k2] (list (at x 'lo) (at x 'hi)) x y {a1: (sum h1)
                                                                                        a2: (min h2)})
                          c1: c1
                          c2: c2
                          c3: c3
                          c4: c4
                          c5: (if (== a1 0) a2 0Nf)}))
       (select {from: (xcol t [c1 c2 c3 c4])
                k1: c1
                k2: (as 'I64 c3)
                lo: ((fn [t ok] (if ok (if (>= t (- -9223372036854775807 -1)) (+ t -1) -9223372036854775807) 9223372036854775807)) (as 'I64 c3) (and (not (nil? c1)) (not (nil? c3))))
                hi: ((fn [t ok] (if ok t 0Nl)) (as 'I64 c3) (and (not (nil? c1)) (not (nil? c3))))
                c1: c1
                c2: c2
                c3: c3
                c4: c4})
       (select {from: (xcol t [c1 c2 c3 c4])
                k1: c1
                k2: (as 'I64 c3)
                h1: (nil? c4)
                h2: c4}))

