#!/bin/bash
# kullanım: olc.sh <etiket> <saniye> <pid...>
S=${S:-.}   # cagri.log'un bulunduğu klasör
lab=$1; dur=$2; shift 2
cpu() { ps -o time= -p "$(echo $@ | tr ' ' ,)" 2>/dev/null | awk -F'[:.]' '{t+=$1*60+$2+$3/100} END{printf "%.2f",t}'; }
c0=$(cpu "$@"); n0=$(wc -l < $S/cagri.log); /usr/bin/true & p0=$!
perl -e "select(undef,undef,undef,$dur)"
/usr/bin/true & p1=$!; c1=$(cpu "$@"); n1=$(wc -l < $S/cagri.log)
echo "$lab: yeni süreç=$((p1-p0-1)) skillshare+git çağrısı=$((n1-n0)) cpu(app+core+kovan)=$(echo "$c1 - $c0" | bc) sn"
