#!/bin/sh
# L1..L5 now, L6..L8 four seconds later, then idle: for logs --tail and --since.
for i in 1 2 3 4 5; do echo L$i; done
sleep 4
for i in 6 7 8; do echo L$i; done
sleep 600
