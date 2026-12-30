// Executable specimens for both the standalone and embedded Design Lab.
import {transform} from "esbuild"
import {writeFileSync,readFileSync} from "node:fs"
const studies = [
["Ridgeline",`const [leg,setLeg]=useState(3,"leg")
const [back,setBack]=useState(false,"back")
const alt=[210,410,365,660,890,720,1100]
const pts=alt.slice(0,leg+1).map((h,i)=>[16+i*44,152-h/9])
const [x,y]=pts[pts.length-1]
const km=leg*1.6*(back?2:1)
return <Col>
<Title>Up to the ridge</Title>
<Caption>Lake trail · Six stages</Caption>
<Drawing label="Elevation along the lake trail" width={300} height={165}>
<Polygon points={[[16,148],...pts,[x,148]]} tone="muted"/>
<Polyline points={alt.map((h,i)=>[16+i*44,152-h/9])} tone="muted"/>
<Polyline points={pts} tone="accent"/>
<Circle cx={x} cy={y} r={4} tone="gold"/>
<Label x={Math.min(272,x)} y={y-15}>{alt[leg]} m</Label>
<Line x1={16} y1={148} x2={280} y2={148} tone="muted"/>
</Drawing>
<Grid columns={2}><Metric label="Distance" value={km} unit=" km"/><Metric label="Walking time" value={String(Math.round(km*15))} unit="min"/></Grid>
<Slider label="Turnaround" value={leg} min={1} max={6} step={1} onChange={setLeg}/>
<Toggle label="Include the walk back" checked={back} onChange={setBack}/>
<Disclosure label="Stage heights"><Table headers={["Stage","Height"]} rows={alt.map((a,i)=>[i,a+" m"])}/></Disclosure>
</Col>`],
["Camera bag",`const [packed,setPacked]=useState({},"packed")
const kit=[["Camera",510],["35 mm",280],["85 mm",470],["Battery",60]]
const weight=kit.reduce((sum,[name,g])=>sum+(packed[name]?g:0),0)
return <Col><Title>Camera bag</Title>
<Card><Caption>{weight>1000?"Over the limit":"Room left"}</Caption><Value tone={weight>1000?"warning":"ink"}>{Math.abs(1000-weight)} g</Value>
<Bar label="Packed" value={weight} max={1000} unit=" g"/></Card>
{kit.map(([name,g])=><Check label={name+" · "+g+" g"} checked={!!packed[name]} onChange={v=>setPacked({...packed,[name]:v})}/>)}
<Button onClick={()=>setPacked({})}>Unpack</Button></Col>`],
["Cut list",`const [cut,setCut]=useState("Wide","cut")
const [duration,setDuration]=useState(4,"duration")
const [rating,setRating]=useState(3,"rating")
const [name,setName]=useState("Evening light","name")
const [notes,setNotes]=useState("Hold until the last train leaves.","notes")
const [lens,setLens]=useState("35 mm","lens")
const [take,setTake]=useState("Take 1","take")
return <Col><Heading>Shot notes</Heading><Input label="Title" value={name} onChange={setName}/>
<Segment label="Framing" options={["Wide","Medium","Close"]} value={cut} onChange={setCut}/>
<Chips label="Lens" options={["24 mm","35 mm","85 mm"]} value={lens} onChange={setLens}/>
<Row><Choice label="Take" options={["Take 1","Take 2","Take 3"]} value={take} onChange={setTake}/><Spacer/><Badge tone="gold">{cut}</Badge></Row>
<Stepper label="Duration" min={1} max={18} value={duration} step={1} unit=" s" onChange={setDuration}/>
<Notes label="Notes" value={notes} onChange={setNotes}/><Rating label="Keep this take?" value={rating} onChange={setRating}/></Col>`],
["A day out",`const [date,setDate]=useState("2027-01-09","date")
const [time,setTime]=useState("10:30","time")
return <Col><Title>A morning in Paris</Title>
<DateInput label="Day" value={date} onChange={setDate}/><TimeInput label="Start" value={time} onChange={setTime}/>
<Timeline><Moment label={time}><Text>Walk through the garden</Text><Caption>Allow half an hour</Caption></Moment><Moment label="Next"><Text>Meet at the fountain</Text></Moment></Timeline>
<MapPin label="Jardin du Luxembourg" latitude={48.846} longitude={2.337}/>
<Detail label="Walking"><Emphasis>2.4 km</Emphasis></Detail>
<SymbolTile symbol="tram" label="Return"><Caption>Take the RER from Luxembourg</Caption></SymbolTile></Col>`],
["Numbers",`const v=[3,6,4,7,5,9]
return <Col><Title>Six weeks of running</Title><Delta label="Distance" value={6} unit=" km" tone="accent"/>
<LineChart label="Distance · km" values={v}/>
<Grid columns={2}><Ring label="Runs" value={6} max={8}/><Fraction value={6} max={8}/></Grid>
<Gauge label="Goal · km" value={34} min={0} max={40}/>
<BarChart label="Time · min" values={v.map(n=>n*6)}/>
<AreaChart label="Climb · m" values={v.map(n=>n*12)}/>
<Sparkline label="Pace" values={[6.4,6,6.1,5.9,6.1,5.7]}/>
<Donut label="Surface · km" labels={["Trail","Road","Track"]} values={[20,9,5]}/>
<Scatter label="Distance and time" points={v.map((n,i)=>[n,n*6-i])}/>
<Heatmap label="Week by week" rows={[[3,6,4],[7,5,9]]}/></Col>`],
["Light",`const [angle,setAngle]=useState(30,"angle")
const end=44+40/Math.tan(angle*Math.PI/180)
return <Col><Title>Light and shadow</Title><Drawing label="A pole in sunlight" width={300} height={146}>
<Ellipse cx={45} cy={24} rx={16} ry={8} tone="gold"/><Rect x={42} y={70} width={4} height={40}/>
<Arrow x1={44} y1={70} x2={end} y2={110} tone="gold"/><Line x1={44} y1={110} x2={end} y2={110} tone="accent"/>
<Arc cx={end} cy={110} r={14} start={180} end={180+angle} tone="gold"/>
<Curve x1={12} y1={119} cx={140} cy={127} x2={290} y2={119} tone="muted"/><Dot x={end} y={110}/>
</Drawing>
<Slider label="Angle" min={10} max={80} step={1} value={angle} onChange={setAngle} unit="°"/>
<Metric label="Shadow of a 2 m pole" value={(end-44)/20} unit=" m"/></Col>`],
["Field notes",`return <Col><Heading>In the margins</Heading><Quote>By six the light had gone blue.</Quote>
<Section label="Colour study"><Wrap><Swatch label="Sun" tone="gold"/><Swatch label="Sea" tone="blue"/><Swatch label="Rose" tone="rose"/></Wrap></Section>
<Divider/><Carousel><Card><Icon symbol="moon"/><Emphasis>Blue hour</Emphasis><Text>Look west.</Text></Card><Card><Icon symbol="sunrise"/><Text>Return before dawn.</Text></Card></Carousel>
<Callout label="Exposures" tone="accent"><Numbered value={1}>Start with the sky.</Numbered>
<Inset><Bullet>Hold the highlights.</Bullet></Inset></Callout>
<Code>ISO 200   f/4   1/60</Code><Footnote>Exposure depends on the scene.</Footnote></Col>`]
]
const tags=new Set(studies.flatMap(([,s])=>Array.from(s.matchAll(/<([A-Z]\w*)/g),m=>m[1])))
const names=Object.values(JSON.parse(readFileSync(new URL("components.json",import.meta.url)))).flat().map(s=>s.split("(")[0])
for(const name of names) if(!tags.has(name)) throw Error(name)
const samples=[]
for(const [name,s] of studies) {
 const {code}=await transform("function Answer(){"+s+"}",{loader:"jsx",jsxFactory:"h",target:"safari18",minifyWhitespace:true})
 samples.push({name,script:code,tags:[...new Set(Array.from(s.matchAll(/<([A-Z]\w*)/g),m=>m[1]))]})
}
writeFileSync(new URL("../../ios/Design/AnswerStudies.json",import.meta.url),JSON.stringify(samples,null,2)+"\n")
console.log(tags.size, "components in",studies.length,"studies")
