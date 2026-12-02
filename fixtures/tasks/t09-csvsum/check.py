import sys; sys.path.insert(0, sys.argv[1])
from data import column_sum
csv_text="name,score\na,10\nb,20\nc,30\n"
assert column_sum(csv_text,"score")==60
assert column_sum("x,y\n1,5\n2,7\n","y")==12
