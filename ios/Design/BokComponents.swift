// Generated from server/visual-lab/components.json by catalog.mjs.
enum BokComponents {
  static let names = "Col Row Card Grid Wrap Carousel Inset Section Divider Spacer Title Heading Text Caption Value Quote Code Bullet Footnote Emphasis Badge Icon Check Toggle Choice Segment Chips Slider Stepper Input Notes DateInput TimeInput Rating Button Disclosure Bar Ring Gauge Metric Delta Table LineChart BarChart AreaChart Sparkline Donut Drawing Rect Circle Line Label Ellipse Arrow Polyline Polygon Arc Curve Dot Timeline Moment Detail Numbered Callout Swatch SymbolTile MapPin Scatter Heatmap Fraction"
  static let allowed = Set(names.split(separator: " ").map(String.init))
  static let groups = [
    ("Layout", ["Col","Row","Card","Grid(columns)","Wrap","Carousel","Inset","Section(label)","Divider","Spacer"]),
    ("Reading", ["Title","Heading","Text","Caption","Value","Quote","Code","Bullet","Footnote","Emphasis","Badge","Icon(symbol)"]),
    ("Interaction", ["Check(label,checked,onChange)","Toggle(label,checked,onChange)","Choice(label,options,value,onChange)","Segment(label,options,value,onChange)","Chips(label,options,value,onChange)","Slider(label,min,max,step,value,onChange,unit)","Stepper(label,min,max,step,value,onChange,unit)","Input(label,value,onChange)","Notes(label,value,onChange)","DateInput(label,value,onChange)","TimeInput(label,value,onChange)","Rating(label,value,onChange)","Button(onClick)","Disclosure(label)"]),
    ("Data", ["Bar(label,value,max,unit)","Ring(label,value,max,unit)","Gauge(label,value,min,max)","Metric(label,value,unit)","Delta(label,value,unit)","Table(headers,rows)","LineChart(label,values,labels)","BarChart(label,values,labels)","AreaChart(label,values,labels)","Sparkline(label,values)","Donut(label,values,labels)"]),
    ("Drawing", ["Drawing(label,width,height)","Rect(x,y,width,height)","Circle(cx,cy,r)","Line(x1,y1,x2,y2)","Label(x,y)","Ellipse(cx,cy,rx,ry)","Arrow(x1,y1,x2,y2)","Polyline(points)","Polygon(points)","Arc(cx,cy,r,start,end)","Curve(x1,y1,cx,cy,x2,y2)","Dot(x,y)"]),
    ("Details", ["Timeline","Moment(label)","Detail(label)","Numbered(value)","Callout(label)","Swatch(label)","SymbolTile(symbol,label)","MapPin(label,latitude,longitude)","Scatter(label,points)","Heatmap(label,rows)","Fraction(value,max)"]),
  ]
}
