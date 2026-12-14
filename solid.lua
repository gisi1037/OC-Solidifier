-- solid.lua  |  GTNH 2.9.1 / OpenOS / GTNH OpenComputers 1.12.71
-- Connect an Adapter to an ME Interface. Keep the interface idle and isolated.
-- solid preview   |   solid apply   |   solid undo <backup>
-- Optional: addr=prefix side=0 slot=4 pick=4:2  (picks option 2 for slot 4)
-- Zero-count molds and circuits stay in the machine. Outputs are never edited.
local component=require("component")
local ser=require("serialization")
local fs=require("filesystem")
local shell=require("shell")
local args={...}
local cmd=args[1] or "preview"
local function usage()
  print("solid preview|apply [addr=prefix] [side=0..5] [slot=N] [pick=N:K ...]")
  print("solid apply --skip-errors   Convert resolved slots and report skips")
  print("solid undo <backup> [slot=N]    solid list")
  print("Use an idle ME Interface. Supply reusable molds in the machine.")
end
if cmd=="help" or cmd=="-h" or cmd=="--help" then usage() return end
local opt,picks={},{}
for i=(cmd=="undo" and 3 or 2),#args do
  local k,v=args[i]:match("^(%a+)=(.+)$")
  if args[i]=="--skip-errors" and cmd=="apply" then opt.skip=true
  elseif k=="pick" then
    local a,b=v:match("^(%d+):(%d+)$")
    assert(a,"Expected pick=slot:option")
    picks[tonumber(a)]=tonumber(b)
  elseif k=="slot" or k=="side" then
    assert(v:match("^%d+$"),"Use a numeric "..k)
    opt[k]=tonumber(v)
  elseif k=="addr" then opt.addr=v
  else usage() return end
end
assert(not opt.side or opt.side<=5,"Invalid side")
assert(not opt.slot or opt.slot>0,"Slots start at 1")
local function loadBackup(path)
  local f=assert(io.open(path,"rb"))
  local raw=f:read("*a"); f:close()
  local b=assert(ser.unserialize(raw))
  assert(b.format=="solid291v1" and b.rows and b.addr,"Invalid backup")
  return b
end
local saved
if cmd=="undo" then
  assert(args[2],"Specify a backup file")
  saved=loadBackup(shell.resolve(args[2]))
  opt.addr,opt.side=saved.addr,saved.side
elseif cmd~="apply" and cmd~="preview" and cmd~="list" then usage() return end
-- Adapters expose the adjacent driver's component. Its name is not fixed.
-- In component.methods, false means synchronized, not missing.
local function discover()
  local found,seen={},0
  local required={"getInterfacePattern","setInterfacePatternInput","clearInterfacePatternInput"}
  local function probe(addr,...)
    local ok,value,reason=pcall(component.invoke,addr,"getInterfacePattern",...)
    if not ok then return false,tostring(value) end
    if value==nil and reason then return false,tostring(reason) end
    return true -- nil without an error is an empty slot
  end
  local function add(addr,kind,side)
    found[#found+1]={addr=addr,side=side}
    print(kind.." addr="..addr..(side and " side="..side or ""))
  end
  for addr,kind in component.list() do
    if not opt.addr or addr:sub(1,#opt.addr)==opt.addr then
      seen=seen+1
      local ok,methods,why=pcall(component.methods,addr)
      if not ok or not methods then
        print(kind.." "..addr..": "..tostring(why or methods))
      else
        local missing={}
        for _,method in ipairs(required) do
          if methods[method]==nil then missing[#missing+1]=method end
        end
        if #missing==0 then
          -- The GTNH block driver allows an omitted slot and defaults to 1.
          -- The part driver requires a side. Never guess by sending a side
          -- to a block, which would shift every write argument by one.
          local block,reason=probe(addr)
          if block then
            if opt.side==nil then add(addr,kind)
            elseif cmd=="list" or opt.addr then print(addr.." is a block. Omit side=.") end
          elseif not saved or saved.side~=nil then
            local before=#found
            for side=opt.side or 0,opt.side or 5 do
              local valid,err=probe(addr,side,1)
              if valid then add(addr,kind,side)
              elseif cmd=="list" and not err:find("no matching part",1,true) then
                print(addr.." side="..side..": "..err)
              end
            end
            if before==#found then print(addr.." no readable interface: "..reason) end
          else print(addr.." backup target unavailable: "..reason) end
        elseif cmd=="list" and (opt.addr or kind:find("adapter") or kind:find("interface")
            or methods.getInterfacePattern~=nil) then
          print(kind.." "..addr.." lacks "..table.concat(missing,", "))
        end
      end
    end
  end
  if cmd=="list" or #found==0 then
    print("Checked "..seen.." components, found "..#found.." compatible interfaces.")
    if #found==0 then
      print("Connect the Adapter to this OC network and an ME Interface.")
      print("Check the Adapter face touching the interface. Run solid list.")
    end
  end
  return found
end
local candidates=discover()
if cmd=="list" or #candidates==0 then return end
if #candidates>1 then
  print("Multiple interfaces. Select addr=prefix and, if needed, side=N. No edits.")
  return
end
local address=candidates[1].addr
opt.side=candidates[1].side
local function api(method,...)
  if opt.side then return component.invoke(address,method,opt.side,...) end
  return component.invoke(address,method,...)
end
local function hex(s)
  if not s or #s==0 then return "-" end
  return (s:gsub(".",function(c) return string.format("%02x",c:byte()) end))
end
local function bytes(s)
  if not s or s=="-" then return nil end
  return (s:gsub("..",function(c) return string.char(tonumber(c,16)) end))
end
local function tagKey(tag)
  -- Ignore the gzip header, which varies between JVMs.
  if tag and tag:sub(1,2)==string.char(31,139) then tag=tag:sub(11) end
  return hex(tag)
end
local function int(n)
  assert(type(n)=="number" and n>0 and n<=9007199254740991 and n%1==0,
         "Count outside exact Lua range")
  return string.format("%.0f",n)
end
local function norm(list)
  assert(type(list)=="table","Pattern details missing")
  local t={}
  for i,x in pairs(list) do
    if type(i)=="number" and x then
      assert(i>=1 and i<=512 and x.name,"Invalid stack or slot")
      local fluid=x.amount~=nil or x.type=="fluid"
      assert(not x.hasTag or (not fluid and type(x.tag)=="string"),"Cannot preserve hidden NBT")
      assert(fluid or x.damage~=nil,"Missing item damage")
      t[i]={name=x.name,d=not fluid and x.damage or nil,q=int(x.size or x.amount),tag=hex(x.tag)}
    end
  end
  return t
end
local function read(slot)
  local p,reason=api("getInterfacePattern",slot)
  if not p then assert(not reason,reason);return nil end
  assert(p.isCraftable==false,"Not an AE2 processing pattern")
  return {ins=norm(p.inputs),outs=norm(p.outputs),label=next(p.outputs) and
    (p.outputs[next(p.outputs)].label or p.outputs[next(p.outputs)].name) or "?"}
end
local function eq(a,b)
  for i,x in pairs(a) do
    local y=b[i]
    if not y or x.name~=y.name or x.d~=y.d or x.q~=y.q or x.tag~=y.tag then return false end
  end
  for i in pairs(b) do if not a[i] then return false end end
  return true
end
local function replace(slot,target)
  local current=assert(read(slot),"Pattern gone").ins
  local high=0
  for i in pairs(target) do high=math.max(high,i) end
  assert(high>0,"Empty target")
  -- Replace before deleting, so the pattern always has an input.
  local shift=0
  if not target[1] then shift=1 end
  local sparse=false
  for i=1,high do if not target[i] then sparse=true end end
  if sparse then
    local top=0
    for i in pairs(current) do top=math.max(top,i) end
    for i=top,2,-1 do assert(api("clearInterfacePatternInput",slot,i)) end
  end
  for i=1,high do
    local x=target[i]
    if x then
      local size=tonumber(x.q)
      local detail={name=x.name,damage=x.d,size=size,tag=bytes(x.tag)}
      if not x.d then detail.amount=math.min(size,2147483647) end
      assert(api("setInterfacePatternInput",slot,i+shift,detail,x.d and "item" or "fluid"))
    end
  end
  if sparse then
    if shift==1 then assert(api("clearInterfacePatternInput",slot,1)) end
    return
  end
  -- clearInterfacePatternInput deletes a list element and shifts later indices.
  local top=high
  for i in pairs(current) do top=math.max(top,i) end
  for i=top,high+1,-1 do
    if current[i] then assert(api("clearInterfacePatternInput",slot,i)) end
  end
end
local function checked(slot,outs,expected)
  local p=assert(read(slot),"Pattern gone")
  assert(eq(p.outs,outs),"Output changed in slot "..slot)
  assert(eq(p.ins,expected),"Input mismatch in slot "..slot)
end
local function describe(ins)
  local parts={}
  for _,x in ipairs(ins) do
    parts[#parts+1]=x.q..(x.d and "x " or "L ")..x.name..(x.d and ":"..x.d or "")
  end
  return table.concat(parts," + ")
end
local skipped={}
local function skip(slot,reason)
  skipped[#skipped+1]=slot
  print("Skipped slot "..slot..": "..tostring(reason))
end
local function summary()
  if #skipped>0 then
    table.sort(skipped)
    print("Skipped "..#skipped.." slot(s): "..table.concat(skipped,", "))
  end
end
local function run(rows,undo)
  local pending={}
  for _,r in ipairs(rows) do
    if not opt.slot or r.slot==opt.slot then
      local before,after=r.old,r.new
      if undo then before,after=after,before end
      local p=assert(read(r.slot),"Missing slot "..r.slot)
      assert(eq(p.outs,r.outs),"Output changed in slot "..r.slot)
      if not eq(p.ins,after) then
        -- Also accept a partially completed write during recovery.
        if undo and not eq(p.ins,before) then
          for i,x in pairs(p.ins) do
            assert(eq({x},{r.old[i]}) or eq({x},{r.new[i]}),"Unrelated edit in slot "..r.slot)
          end
        else assert(eq(p.ins,before),"Inputs changed in slot "..r.slot) end
        pending[#pending+1]={slot=r.slot,outs=r.outs,src=p.ins,dst=after}
      end
    end
  end
  local changed=0
  for i,r in ipairs(pending) do
    checked(r.slot,r.outs,r.src)
    local ok,err=pcall(function()
      replace(r.slot,r.dst);checked(r.slot,r.outs,r.dst)
    end)
    if not ok then
      print("Failed slot "..r.slot..": "..tostring(err))
      for j=i,(opt.skip and i or 1),-1 do
        local a=pending[j]
        local done,msg=pcall(function()
          local p=assert(read(a.slot))
          assert(eq(p.outs,a.outs),"Output changed")
          if not eq(p.ins,a.src) then replace(a.slot,a.src) end
          checked(a.slot,a.outs,a.src)
        end)
        if not done then
          print("CHECK SLOT "..a.slot.." manually: "..tostring(msg))
          if opt.skip then error("Could not verify rollback. Stopped. Check the backup.") end
        end
      end
      if not opt.skip then error("Stopped. Check rollback messages and backup.") end
      skip(r.slot,"write failed, original verified")
    else
      changed=changed+1
      print((undo and "Restored " or "Verified ")..r.slot)
    end
  end
  print(changed.." slot(s) changed.")
  summary()
end
if saved then run(saved.rows,true) return end
local function catalog()
return [===[
F1 molten.cosmicneutronium
F2 molten.infinity
F3 for.honey
F4 molten.bloodinfusediron
F5 molten.manasteel
F6 molten.gaiaspirit
F7 molten.terrasteel
F8 molten.elvenelementium
F9 molten.draconiumawakened
F10 molten.draconium
F11 molten.rubber
F12 refinedglue
F13 molten.darksteel
F14 molten.electricalsteel
F15 molten.energeticalloy
F16 molten.vibrantalloy
F17 molten.redstonealloy
F18 molten.conductiveiron
F19 molten.pulsatingiron
F20 molten.soularium
F21 molten.endsteel
F22 molten.crudesteel
F23 molten.crystallinealloy
F24 molten.melodicalloy
F25 molten.stellaralloy
F26 molten.crystallinepinkslime
F27 molten.energeticsilver
F28 molten.vividalloy
F29 enriched naquadah goo
F30 naquadah goo
F31 naquadria goo
F32 molten.heeendium
F33 molten.electrotine
F34 molten.steel
F35 molten.reinforced
F36 molten.galgadorian
F37 molten.enhancedgalgadorian
F38 molten.ultimet
F39 molten.vulcanite
F40 molten.dalisenite
F41 molten.redsteel
F42 molten.adamantium
F43 molten.invar
F44 molten.shadowsteel
F45 molten.mytryl
F46 molten.naquadahenriched
F47 molten.high durability compound steel
F48 molten.ademic steel
F49 molten.hsse
F50 molten.castiron
F51 molten.meteoriciron
F52 molten.infinitycatalyst
F53 molten.rosegold
F54 molten.oriharukon
F55 molten.chrysotile
F56 molten.adamantium alloy
F57 molten.duranium
F58 molten.mysteriouscrystal
F59 molten.stainlesssteel
F60 molten.ironwood
F61 molten.vanadiumsteel
F62 molten.precious metals alloy
F63 molten.enriched naquadah alloy
F64 molten.damascussteel
F65 molten.magnalium
F66 molten.knightmetal
F67 molten.infusedgold
F68 molten.ichorium
F69 molten.callistoice
F70 molten.extremely unstable naquadah
F71 molten.zn-th alloy
F72 molten.darkiron
F73 molten.shadow
F74 molten.ledox
F75 molten.cobaltbrass
F76 molten.naquadah
F77 molten.rhodium-plated palladium
F78 molten.bismuthbronze
F79 molten.tritanium
F80 molten.signalium
F81 molten.enderiumbase
F82 molten.tinalloy
F83 molten.fierysteel
F84 molten.tungstencarbide
F85 molten.vyroxeres
F86 molten.hikarium
F87 molten.bluesteel
F88 molten.alduorite
F89 molten.blackplutonium
F90 molten.atomic separation catalyst
F91 molten.ceruclase
F92 molten.tpvalloy
F93 molten.hsss
F94 molten.meteoricsteel
F95 molten.ruthenium
F96 molten.rhodium
F97 molten.pigiron
F98 molten.blackbronze
F99 molten.trinium
F100 molten.mar-ce-m200 steel
F101 molten.electrumflux
F102 molten.hssg
F103 molten.osmiridium
F104 molten.metastable oganesson
F105 molten.shirabon
F106 molten.duralumin
F107 molten.electrum
F108 molten.desh
F109 molten.shadowiron
F110 molten.quantium
F111 molten.naquadahalloy
F112 molten.ruridit
F113 molten.blacksteel
F114 molten.void
F115 molten.lumiium
F116 molten.artherium-sn
F117 molten.enderium
F118 molten.chrome
F119 molten.gold
F120 molten.titanium
F121 molten.tungsten
F122 molten.osmium
F123 molten.tungstensteel
F124 molten.manganese
F125 molten.molybdenum
F126 molten.aluminium
F127 molten.tantalum hafnium carbide
F128 molten.iridium
F129 molten.palladium
F130 molten.platinum
F131 molten.neodymium
F132 molten.neutronium
F133 molten.silver
F134 molten.thorium
F135 molten.orichalcum
F136 steel.molten
F137 manyullyn.molten
F138 pigiron.molten
F139 iron.molten
F140 obsidian.molten
F141 bronze.molten
F142 copper.molten
F143 ardite.molten
F144 alumite.molten
F145 molten.bedrockiumingots
F146 cobalt.molten
F147 ender
F148 molten.ardite
F149 molten.manyullyn
F150 molten.aluminiumbrass
F151 molten.alumite
F152 stone.seared
F153 molten.tin
F154 molten.brass
F155 glue
F156 blood
F157 molten.thaumium
F158 mercury
F159 molten.glass
F160 molten.iron
F161 molten.nickelzincferrite
F162 molten.borosilicateglass
F163 molten.universium
F164 molten.transcendentmetal
F165 molten.orundum
F166 molten.zircaloy-4
F167 molten.zircaloy-2
F168 molten.incoloy-903
F169 molten.mar-m200 steel
F170 molten.lithium chloride
F171 molten.tanmolyium beta-c
F172 molten.magnesia
F173 molten.californium
F174 molten.calcium
F175 molten.bartimaeusnek
F176 molten.tairitsu
F177 phosphoricacid_gt5u
F178 iodine
F179 calcium fluoride
F180 calcium chloride
F181 ruthenium tetroxide
F182 molten.tellurium
F183 molten.obsidian
F184 molten.reinforcedglass
F185 molten.silicone
F186 molten.styrenebutadienerubber
F187 wet.concrete
F188 unformed hexanite
F189 molten.force
F190 molten.vinteum
F191 molten.blaze
F192 plasma.helium
F193 exciteddtrc
F194 molten.rhugnor
F195 molten.graniteblack
F196 molten.granitered
F197 molten.triniumnaquadahcarbonite
F198 molten.staballoy
F199 molten.tantalloy60
F200 molten.tantalloy61
F201 molten.europium
F202 molten.potin
F203 molten.maragingsteel300
F204 molten.maragingsteel350
F205 molten.inconel690
F206 molten.inconel792
F207 molten.hastelloyx
F208 molten.lead
F209 molten.copper
F210 molten.bronze
F211 molten.plastic
F212 molten.niobiumtitanium
F213 molten.polybenzimidazole
F214 molten.spacetime
F215 molten.bedrockium
F216 molten.polytetrafluoroethylene
F217 molten.polyvinylchloride
F218 molten.nickel
F219 molten.cobalt
F220 molten.radoxpoly
F221 molten.bluealloy
F222 molten.americium
F223 molten.antimony
F224 molten.arsenic
F225 molten.astralsilver
F226 molten.batteryalloy
F227 molten.beryllium
F228 molten.bismuth
F229 molten.deepiron
F230 molten.dysprosium
F231 molten.caesium
F232 molten.cerium
F233 molten.chromiumdioxide
F234 molten.annealedcopper
F235 molten.cupronickel
F236 molten.kanthal
F237 molten.erbium
F238 molten.gadolinium
F239 molten.gallium
F240 molten.holmium
F241 molten.indium
F242 molten.mithril
F243 molten.naquadria
F244 molten.lanthanum
F245 molten.lutetium
F246 molten.magnesium
F247 molten.plutonium
F248 molten.plutonium241
F249 molten.praseodymium
F250 molten.nichrome
F251 molten.niobium
F252 molten.niobiumnitride
F253 molten.promethium
F254 molten.solderingalloy
F255 molten.sterlingsilver
F256 molten.redalloy
F257 molten.rubidium
F258 molten.samarium
F259 molten.scandium
F260 molten.silicon
F261 molten.sunnarium
F262 molten.uranium
F263 molten.uranium235
F264 molten.tantalum
F265 molten.terbium
F266 molten.thulium
F267 molten.vanadium
F268 molten.vanadiumgallium
F269 molten.ytterbium
F270 molten.yttrium
F271 molten.yttriumbariumcuprate
F272 molten.zinc
F273 molten.hellishmetal
F274 molten.siliconsolargrade
F275 molten.nickelaluminide
F276 molten.lithium
F277 molten.potassium
F278 molten.strontium
F279 molten.barium
F280 molten.tengampurified
F281 molten.tengamattuned
F282 molten.superconductoruivbase
F283 molten.superconductorumvbase
F284 molten.eternity
F285 molten.magmatter
F286 molten.sixphasedcopper
F287 molten.mellion
F288 molten.creon
F289 molten.prismaticnaquadah
F290 molten.shijima
F291 molten.churitsu
F292 molten.epoxid
F293 molten.polycaprolactam
F294 molten.rubracium
F295 molten.enrichedholmium
F296 molten.whitedwarfmatter
F297 molten.blackdwarfmatter
F298 molten.epoxidfiberreinforced
F299 molten.polyphenylenesulfide
F300 molten.polystyrene
F301 molten.kevlar
F302 molten.realgar
F303 molten.tartarite
F304 molten.superconductoruevbase
F305 molten.galliumarsenide
F306 molten.indiumgalliumphosphide
F307 molten.flerovium_gt5u
F308 molten.longasssuperconductornameforuhvwire
F309 molten.longasssuperconductornameforuvwire
F310 molten.pentacadmiummagnesiumhexaoxid
F311 molten.titaniumonabariumdecacoppereikosaoxid
F312 molten.uraniumtriplatinid
F313 molten.vanadiumtriindinid
F314 molten.tetraindiumditindibariumtitaniumheptacoppertetrakaidekaoxid
F315 molten.tetranaquadahdiindiumhexaplatiumosminid
F316 molten.redstone
F317 molten.glowstone
F318 molten.boron
F319 liquid_sodium
F320 liquid_toluene
F321 dye.chemical.dyeblack
F322 dye.chemical.dyered
F323 dye.chemical.dyegreen
F324 dye.chemical.dyebrown
F325 dye.chemical.dyeblue
F326 dye.chemical.dyepurple
F327 dye.chemical.dyecyan
F328 dye.chemical.dyelightgray
F329 dye.chemical.dyegray
F330 dye.chemical.dyepink
F331 dye.chemical.dyelime
F332 dye.chemical.dyeyellow
F333 dye.chemical.dyelightblue
F334 dye.chemical.dyemagenta
F335 dye.chemical.dyeorange
F336 dye.chemical.dyewhite
F337 milk
F338 molten.cheese
F339 glass.molten
F340 liquidcrystalkevlar
F341 quarkgluonplasma
F342 lava
F343 ic2distilledwater
F344 water
F345 molten.abyssalalloy
F346 molten.advancednitinol
F347 molten.ancientgranite
F348 molten.arcanite
F349 molten.arceusalloy2b
F350 molten.astraltitanium
F351 molten.babbitalloy
F352 molten.blackmetal
F353 molten.blacktitanium
F354 molten.bloodsteel
F355 molten.botmium
F356 molten.celestialtungsten
F357 molten.chromaticglass
F358 molten.cinobitea243
F359 molten.curium
F360 molten.dragonblood
F361 molten.eglinsteel
F362 molten.energycrystal
F363 molten.fermium
F364 molten.germanium
F365 molten.grisium
F366 molten.hs188a
F367 molten.hastelloyc276
F368 molten.hastelloyn
F369 molten.hastelloyw
F370 molten.helicopter
F371 molten.hypogen
F372 molten.incoloy020
F373 molten.incoloyds
F374 molten.incoloyma956
F375 molten.inconel625
F376 molten.indalloy140
F377 molten.iodine
F378 molten.lafiumcompound
F379 molten.laurenium
F380 molten.lithium7
F381 molten.maragingsteel250
F382 molten.neptunium
F383 molten.niobiumcarbide
F384 molten.nitinol60
F385 molten.octiron
F386 molten.pikyonium64b
F387 molten.plutonium238
F388 molten.polonium
F389 molten.protactinium
F390 molten.quantum
F391 molten.radium
F392 molten.rhenium
F393 molten.runite
F394 molten.selenium
F395 molten.siliconcarbide
F396 molten.stellite
F397 molten.talonite
F398 molten.tantalumcarbide
F399 molten.technetium
F400 molten.thallium
F401 molten.titansteel
F402 molten.triniumnaquadahalloy
F403 molten.triniumtitaniumalloy
F404 molten.tumbaga
F405 molten.tungstentitaniumcarbide
F406 molten.uranium232
F407 molten.uranium233
F408 molten.watertightsteel
F409 molten.zeron100
F410 molten.zirconiumcarbide
F411 molten.hg1223
F412 molten.ammoniumbifluoride
F413 molten.berylliumfluoride
F414 molten.berylliumhydroxide
F415 molten.lftrfuel1
F416 molten.lftrfuel2
F417 molten.lftrfuel3
F418 molten.lithiumfluoride
F419 neptuniumhexafluoride
F420 seleniumhexafluoride
F421 technetiumhexafluoride
F422 molten.thoriumhexafluoride
F423 molten.thoriumtetrafluoride
F424 molten.uraniumhexafluoride
F425 molten.uraniumtetrafluoride
F426 zirconiumtetrafluoride
I1 gregtech:gt.metaitem.01 32306 0 -
I2 gregtech:gt.metaitem.01 32308 0 -
I3 gregtech:gt.metaitem.01 32309 0 -
I4 gregtech:gt.metaitem.01 32307 0 -
I5 gregtech:gt.metaitem.01 32314 0 -
I6 dreamcraft:MoldBoots 0 0 -
I7 TConstruct:toolRod 0 1 -
I8 TConstruct:toolRod 10 1 -
I9 TConstruct:toolRod 11 1 -
I10 TConstruct:toolRod 12 1 -
I11 TConstruct:toolRod 13 1 -
I12 TConstruct:toolRod 14 1 -
I13 TGregworks:tGregToolPartToolRod 1500 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e074cc29cdcdcccb2ccd650000b94d68301a000000
I14 TGregworks:tGregToolPartToolRod 1501 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61100b49cc2b49cc29cdf5484ccbcb2ccd754e2c4aca4c4965000007ccc88c27000000
I15 TGregworks:tGregToolPartToolRod 1503 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160734e2c4acacf6300006bb4178817000000
I16 TGregworks:tGregToolPartToolRod 1504 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc616073ce28cacf4d650000db3002bd17000000
I17 TGregworks:tGregToolPartToolRod 1505 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc616071cfcf496100001ff1959415000000
I18 TGregworks:tGregToolPartToolRod 1506 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f72cca4cc92ccd6500006ecf7ddb18000000
I19 TGregworks:tGregToolPartToolRod 1508 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f44dcc4b4fcc4b2d4e6500003cf36b341a000000
I20 TGregworks:tGregToolPartToolRod 1509 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f2cdcfa94c4a49cd2bcd6500000611bc2d1b000000
I21 TGregworks:tGregToolPartToolRod 1510 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f44bcd4fa9cccd2ccd65000014b055511a000000
I22 TGregworks:tGregToolPartToolRod 1511 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f24b2d2d29cacfcb2ccd650000906304df1b000000
I23 TGregworks:tGregToolPartToolRod 1513 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f32fcecd2ccd650000b88f840e17000000
I24 TGregworks:tGregToolPartToolRod 1514 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00c48ccc9494cc92ccd65000040fb2b6a1a000000
I25 TGregworks:tGregToolPartToolRod 1515 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e008c8492cc9cc2bcd650000e329cd9519000000
I26 TGregworks:tGregToolPartToolRod 1518 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600bcecc294b2d620000689bd1e817000000
I27 TGregworks:tGregToolPartToolRod 1519 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600fc9c82fca2ccd6500002ba994c618000000
I28 TGregworks:tGregToolPartToolRod 1520 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e008c92c49cccb2ccd65000063b2cbc919000000
I29 TGregworks:tGregToolPartToolRod 1521 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00829cd4b2f2e49cd630000589a20fa19000000
I30 TGregworks:tGregToolPartToolRod 1524 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160092a4daa640000001fc3f615000000
I31 TGregworks:tGregToolPartToolRod 1526 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f4484d75cd4bc92ccd650000e1be82b71a000000
I32 TGregworks:tGregToolPartToolRod 1527 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e073cecf4b294d2ec92c4bf52ccacf6300001c6c39fa1f000000
I33 TGregworks:tGregToolPartToolRod 1528 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e077cd494d2e29ca4c4ecc092e494dcd610000f52a10e620000000
I34 TGregworks:tGregToolPartToolRod 1529 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00d29cd4b2f2e49cd0b2e494dcd6100008c95c1f41e000000
I35 TGregworks:tGregToolPartToolRod 1531 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00d28cd294e2cc9cc4bf72ccacf63000025c6b85f1e000000
I36 TGregworks:tGregToolPartToolRod 1532 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e074294a4ccecfcb2ccd6500008fb8d4cc1a000000
I37 TGregworks:tGregToolPartToolRod 1533 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc611074294a4ccecfcb2ccd752c4fcc4ecd4b4d610000d4dc22a622000000
I38 TGregworks:tGregToolPartToolRod 1535 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f22fca4cce48cc492ecd65000062beab0b1b000000
I39 TGregworks:tGregToolPartToolRod 1536 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0724c49cc4dcc2bc92ccd650000c01fdc861b000000
I40 TGregworks:tGregToolPartToolRod 1537 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e074cc4929cd2fca2c4965000004d71a6e1a000000
I41 TGregworks:tGregToolPartToolRod 1538 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc616075cc4d4a2d62000030ca64a916000000
I42 TGregworks:tGregToolPartToolRod 1544 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0714e2d2a292d0e2c4d2c2aa9620000c5308e0c1d000000
I43 TGregworks:tGregToolPartToolRod 1545 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0744e2d2a4dce492c4e6500003c5e71141a000000
I44 TGregworks:tGregToolPartToolRod 1546 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e070492ccaf62ccacf63000014abc0ba19000000
I45 TGregworks:tGregToolPartToolRod 1547 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc616071492dce600000eac0470715000000
I46 TGregworks:tGregToolPartToolRod 1548 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e070292d4acccb2ccd6500004ce1cf2d19000000
I47 TGregworks:tGregToolPartToolRod 1549 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e071cd494d2e292acd75cb29ad600000f9cc088c1d000000
I48 TGregworks:tGregToolPartToolRod 1550 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e071cd4b01b24a739d128b531900a5c763021d000000
I49 TGregworks:tGregToolPartToolRod 1551 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e070cd4b01b24a7319001349ea2119000000
I50 TGregworks:tGregToolPartToolRod 1553 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e072cb4c2daa0c2e494dcd6100002b1850011b000000
I51 TGregworks:tGregToolPartToolRod 1562 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f6cc4b2b2d4e4d71cfcf49610000f07f58fb1c000000
I52 TGregworks:tGregToolPartToolRod 1563 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f2cc4b2b2d4e4d71cc2c620000e61084a71b000000
I53 TGregworks:tGregToolPartToolRod 1564 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f6cc4b2b2d4e4d71cb2c4a650000a7b6f0ec1c000000
I54 TGregworks:tGregToolPartToolRod 1565 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f1cc4b2b2d4e4d714d2c2ac96000003792b5f91d000000
I55 TGregworks:tGregToolPartToolRod 1566 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f1cc4b2b2d4e4d090709300000e75d093f1d000000
I56 TGregworks:tGregToolPartToolRod 1567 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f3cc4b2b2d4e4d71cd2b29ca2fa86400007768f5d01f000000
I57 TGregworks:tGregToolPartToolRod 1568 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f1cc4b2b2d4e4df12f4a492d620000dc67d5a71d000000
I58 TGregworks:tGregToolPartToolRod 1572 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f14d2d49cd2fca4cf62ccacf63000023219aa21d000000
I59 TGregworks:tGregToolPartToolRod 1573 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f54d2d49cd2fca4c0e2e494dcd6100004520914e1e000000
I60 TGregworks:tGregToolPartToolRod 1574 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f04b2c2c4d4c49cc600000f6beddff19000000
I61 TGregworks:tGregToolPartToolRod 1575 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f54b2c2c4d4c49cc70ccc9c9af6400004fcb498d1e000000
I62 TGregworks:tGregToolPartToolRod 1576 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110f04b2c2c4d4c49cc70cd2bca4cce484d61000078d2bf1b21000000
I63 TGregworks:tGregToolPartToolRod 1578 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f14b2dc9482d0a2c4d2c2aa962000071b9effe1d000000
I64 TGregworks:tGregToolPartToolRod 1579 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f24b2dc9482d0a2e492c620000f516edd31b000000
I65 TGregworks:tGregToolPartToolRod 1582 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00c29ca2c49cccb2ccd650000e2e1eca01a000000
I66 TGregworks:tGregToolPartToolRod 1583 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc616009cbcf4c610000c68ddecf15000000
I67 TGregworks:tGregToolPartToolRod 1584 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00c2bcd494ecccb2c496500000d10fae31a000000
I68 TGregworks:tGregToolPartToolRod 1585 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00cab2ccaaf482d4a2d6600003864327e1a000000
I69 TGregworks:tGregToolPartToolRod 1586 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00a4acdcc4bcb2f4a4e4d6100001993bf481b000000
I70 TGregworks:tGregToolPartToolRod 1587 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f22fcecd2cca4cc92ccd650000d07275581b000000
I71 TGregworks:tGregToolPartToolRod 1589 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00cce2fcd492cca2ccd650000f3d38ac51a000000
I72 TGregworks:tGregToolPartToolRod 1590 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e074ca294d0dc92f48ac6200003112895e1a000000
I73 TGregworks:tGregToolPartToolRod 1594 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc616077c94ccccdcf4b610000935a382018000000
I74 TGregworks:tGregToolPartToolRod 1595 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e070cd494d2e292acd650000f983b91b19000000
I75 TGregworks:tGregToolPartToolRod 1596 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc616077cd4d2d4acc49610000069fa78218000000
I76 TGregworks:tGregToolPartToolRod 1597 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc611076cdcb48cc4b4e4d714fcc494f4cc9070ae6310000d9b119d224000000
I77 TGregworks:tGregToolPartToolRod 1598 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0764fcc494f4cc90772f21800c47c36581c000000
I78 TGregworks:tGregToolPartToolRod 1599 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0752f4a4dcd0b4e2c28c8c82c4a650000e827a19b1e000000
I79 TConstruct:toolRod 15 1 -
I80 TGregworks:tGregToolPartToolRod 1600 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f5cc2b4b2c620000995ae5da16000000
I81 TGregworks:tGregToolPartToolRod 1602 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f44d4ccf4bccc92ccd650000a6b7fe421a000000
I82 TGregworks:tGregToolPartToolRod 1604 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e074492cca0e2e494dcd610000e8db418e1a000000
I83 TGregworks:tGregToolPartToolRod 1605 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600fc84cf72ccacf63000064028f6318000000
I84 TGregworks:tGregToolPartToolRod 1611 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0084e2c28c8c82c4a6500001f585c0019000000
I85 TGregworks:tGregToolPartToolRod 1612 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00b2e49cccccb492d2e0e2e494dcd610000887cd72f1f000000
I86 TGregworks:tGregToolPartToolRod 1613 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00c49ccab4acccb2c496500002d0d40a61a000000
I87 TGregworks:tGregToolPartToolRod 1614 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e008c9cc73ccc9c9af6400007426c87f19000000
I88 TGregworks:tGregToolPartToolRod 1615 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600dc92f48ac620000b8b77fb516000000
I89 TGregworks:tGregToolPartToolRod 1616 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600fcd29c9cc4d2d6100005244148818000000
I90 TGregworks:tGregToolPartToolRod 1618 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f02ccacf0bcfcf4f6100001d58336819000000
I91 TGregworks:tGregToolPartToolRod 1619 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f7cfc92ccbcc4b650000012379e818000000
I92 TGregworks:tGregToolPartToolRod 1620 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f12f0092004ce49e6c15000000
I93 TGregworks:tGregToolPartToolRod 1621 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e070cc4d2dc9a82c2e61000060c8b07919000000
I94 TGregworks:tGregToolPartToolRod 1622 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600bce484cc92f670000fb62ed5117000000
I95 TGregworks:tGregToolPartToolRod 1623 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00ace484cc92ff72ccacf630000ad68e6e51b000000
I96 TGregworks:tGregToolPartToolRod 1624 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00ece484cc92f0f2e494dcd61000046f0bb201c000000
I97 TGregworks:tGregToolPartToolRod 1625 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0082e494dcd494d4c6300008310e1d819000000
I98 TGregworks:tGregToolPartToolRod 1626 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f6cecb4ccf28c94d2d0172007b8e315f1c000000
I99 TGregworks:tGregToolPartToolRod 1628 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e008ca2f4e75cfcf49610000e98f070919000000
I100 TGregworks:tGregToolPartToolRod 1629 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e076ca494cce762acacfab4a6500009463d6d71c000000
I101 TGregworks:tGregToolPartToolRod 1630 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e075ca2cce2d2dc9702acacfab4a6500009ad76b601e000000
I102 TGregworks:tGregToolPartToolRod 1631 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e072ca494cce0e2e494dcd610000b34d1c4a1b000000
I103 TGregworks:tGregToolPartToolRod 1632 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0084a4d092e494dcd6100006446a9a619000000
I104 TGregworks:tGregToolPartToolRod 1633 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e074ca294d0d2e494dcd610000bc3eea281a000000
I105 TGregworks:tGregToolPartToolRod 1634 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e07549cc4d2c4e2e2d0e2e494dcd610000829ef5cb1e000000
I106 TGregworks:tGregToolPartToolRod 1635 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e073cd4b2d4a4f2dc94c76ccc9c9af6400006d531baf1f000000
I107 TGregworks:tGregToolPartToolRod 1636 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e009cb4c2a4acc2b71ccc9c9af6400004943b0641d000000
I108 TGregworks:tGregToolPartToolRod 1638 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e076ce4f4acc29712a4a2c2e6600009e8906061c000000
I109 TGregworks:tGregToolPartToolRod 1639 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0744f2cca4b2d094a4d610000ece148401a000000
I110 TGregworks:tGregToolPartToolRod 1640 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0714f2cca4b2d894ccdc9c92f67000058a10a841d000000
I111 TGregworks:tGregToolPartToolRod 1644 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e072ce28aa2cce2fc9cc496500005f4b03491b000000
I112 TGregworks:tGregToolPartToolRod 1646 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f12ccacff34d4ccf4b2dc94c660000f69c7f4d1d000000
I113 TGregworks:tGregToolPartToolRod 1647 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00d2e494dcdf14d4ccf4b2dc94c660000d363c2a31e000000
I114 TGregworks:tGregToolPartToolRod 1648 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110f44bcd4fa9cccd2ccdf54d4ccf4b2dc94c660000a1a95f0d22000000
I115 TGregworks:tGregToolPartToolRod 1649 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00f29cd4b2f2e49cd734e2c4aca4c4965000028a6920720000000
I116 TGregworks:tGregToolPartToolRod 1650 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00d4bcc4b4cc92ccd0d2e494dcd6100002f430a5c1e000000
I117 TGregworks:tGregToolPartToolRod 1651 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f1080e766700001bf4a63d15000000
I118 TGregworks:tGregToolPartToolRod 1652 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f1080e766500009996900f15000000
I119 TGregworks:tGregToolPartToolRod 1653 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f1080e0e6600004e23081315000000
I120 TGregworks:tGregToolPartToolRod 1654 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f5494dc9af600000afa099f716000000
I121 TGregworks:tGregToolPartToolRod 1655 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0082c4dcc2bc92ccd650000d75da84619000000
I122 TGregworks:tGregToolPartToolRod 1656 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f3ad2c29aacc610000bf5069c217000000
I123 TGregworks:tGregToolPartToolRod 1657 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e073ca494cce0ec8292dc9cfcb2ccd650000ced862d71f000000
I124 TGregworks:tGregToolPartToolRod 1658 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0764eccc9c92c2ec9f74c4e6500006363da191c000000
I125 TGregworks:tGregToolPartToolRod 1659 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e074292d4acc29cdcdcc6300001ab8c9ed1a000000
I126 TGregworks:tGregToolPartToolRod 1660 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f22fcacc482c2acdcecf630000ab3fc3d41b000000
I127 TGregworks:tGregToolPartToolRod 1661 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600f29cacccb2ccd65000035f3737618000000
I128 TGregworks:tGregToolPartToolRod 1668 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110f0cc4bcbcccb2ca9744e2c49cca92c2e6100005014d49521000000
I129 TGregworks:tGregToolPartToolRod 1673 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e008090873ccc9c9af6400001785c67e19000000
I130 TGregworks:tGregToolPartToolRod 1676 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110f4ad2c0631f34b8b9d8b804ca010007fa459d722000000
I131 TGregworks:tGregToolPartToolRod 1677 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e070cd4b092e494dcd6100008a75623319000000
I132 TGregworks:tGregToolPartToolRod 1679 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110702eaa2c2e49ccc9c9cc4b75ccc9c9af640000734edbd021000000
I133 TGregworks:tGregToolPartToolRod 1680 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f14dcdc94fc94c76ccc9c9af640000f9d879501d000000
I134 TGregworks:tGregToolPartToolRod 1681 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0092e49cdc9492c72ccc9c9af6400005178cbb01d000000
I135 TGregworks:tGregToolPartToolRod 1683 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e077cd4b2d4a4f2dc94c0ececc294b2d6200005967a0e320000000
I136 TGregworks:tGregToolPartToolRod 1684 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00acb2ccb4c71ccc9c9af640000bc2197441b000000
I137 TGregworks:tGregToolPartToolRod 1685 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f04ccec82fca2ccd650000c4e6e03a19000000
I138 TGregworks:tGregToolPartToolRod 1688 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0724fcc4c0c2ec82cca2c610000a10e43f31b000000
I139 TGregworks:tGregToolPartToolRod 1692 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0752e4dca4c8eca2c4acecfcb4c6400009dff71421e000000
I140 TConstruct:toolRod 16 1 -
I141 TGregworks:tGregToolPartToolRod 1701 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00ac9c82fca2ccd353236620000541e2e4c1b000000
I142 TGregworks:tGregToolPartToolRod 1703 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110f04d4ccf4b2dc90f4a2dcecf4b2cc94c66000056c426be21000000
I143 TGregworks:tGregToolPartToolRod 1706 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00c2a2dc948cdcb2ccd6500003a6cc2151a000000
I144 TGregworks:tGregToolPartToolRod 1707 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600fcac84fc92ccd6500008ec25bef18000000
I145 TGregworks:tGregToolPartToolRod 1708 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61100fcac84fc92ccdd50dc8010aa50424e6e42482f80c003b2e1c9f28000000
I146 TGregworks:tGregToolPartToolRod 1710 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61600f2a2dca4cc92c610000a5c1dcd218000000
I147 TGregworks:tGregToolPartToolRod 1712 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6190f6c84ccf70292d4a4ccaccc92ca974cecf2dc82fcd4b092e494dcd6100004af2cac02c000000
I148 TGregworks:tGregToolPartToolRod 1713 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0764c49cdcd4c0e2e494dcd61000099b6343a1c000000
I149 TGregworks:tGregToolPartToolRod 1715 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6190702cc9cfcd4c0e4e2d482c4a2cc9cccf734e2c49cca92c2e61000063c4f4d029000000
I150 TGregworks:tGregToolPartToolRod 1716 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc619074ad28294acd4dcda90ccd2b2e494cca49f54b2c2c4d4c49cc600000884ba2402a000000
I151 TGregworks:tGregToolPartToolRod 1717 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e08acad30dc970ccc9c9af640000715b3e851b000000
I152 TGregworks:tGregToolPartToolRod 1721 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0774c49cc4dcc2bc92ccd75ccc9c9af6400008602e96e20000000
I153 TGregworks:tGregToolPartToolRod 1723 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110f0750cd2754ed5f5353230082e494dcd610000949439a521000000
I154 TGregworks:tGregToolPartToolRod 1725 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00cce4ccf4bccc92ccd650000e5a441c01a000000
I155 TGregworks:tGregToolPartToolRod 1726 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6160f729cdcdcc2ccd65000023793b3518000000
I156 TGregworks:tGregToolPartToolRod 1727 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0712c2ac900324b737583f31800c7f6a17f1d000000
I157 TGregworks:tGregToolPartToolRod 1729 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e07249ccc92c4ecdcb2c4965000053836a1d1b000000
I158 TGregworks:tGregToolPartToolRod 1730 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f0c8cc4e2cca2ccd650000a295b9b719000000
I159 TGregworks:tGregToolPartToolRod 1732 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61100e284a4dcecc2f2df64d2d49cc2976ccc9c9af64000032f3c72424000000
I160 TGregworks:tGregToolPartToolRod 1733 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc611075cd2bca4cce484df14b2c2c4d4c49cc70ccc9c9af64000096f893a026000000
I161 TGregworks:tGregToolPartToolRod 1734 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc6110f64d2d492c2e494cca49f54f4fcc4b2d2ececf630000cf1e892e24000000
I162 TGregworks:tGregToolPartToolRod 1735 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e008cec82c4a4ccacf630000ba37868d19000000
I163 TGregworks:tGregToolPartToolRod 1736 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0704e2c2ef12ccacf630000277d568a19000000
I164 TGregworks:tGregToolPartToolRod 1737 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e08cca2c4acecfcb2ccd650000b0e312291a000000
I165 TGregworks:tGregToolPartToolRod 1740 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e0f44dcc4b2c2e494dcd6100003e8e9cfa1a000000
I166 TGregworks:tGregToolPartToolRod 1741 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e00a492d2a4a2c2e494dcd610000887dca761b000000
I167 TGregworks:tGregToolPartToolRod 1742 1 1f8b08000000000000ffe36260e060e0c84d2c492dca4ccc61e077cd294bcd73cd49cd4dcd2bc92ccd650000356c531b20000000
I168 TConstruct:toolRod 17 1 -
I169 TConstruct:toolRod 18 1 -
I170 TConstruct:toolRod 1 1 -
I171 TConstruct:toolRod 201 1 -
I172 TConstruct:toolRod 202 1 -
I173 TConstruct:toolRod 203 1 -
I174 TConstruct:toolRod 2 1 -
I175 TConstruct:toolRod 314 1 -
I176 TConstruct:toolRod 315 1 -
I177 TConstruct:toolRod 316 1 -
I178 TConstruct:toolRod 31 1 -
I179 TConstruct:toolRod 3 1 -
I180 TConstruct:toolRod 4 1 -
I181 TConstruct:toolRod 500 1 -
I182 TConstruct:toolRod 501 1 -
I183 TConstruct:toolRod 5 1 -
I184 TConstruct:toolRod 6 1 -
I185 TConstruct:toolRod 7 1 -
I186 TConstruct:toolRod 8 1 -
I187 TConstruct:toolRod 9 1 -
I188 minecraft:gravel 0 1 -
I189 ExtraUtilities:cobblestone_compressed 12 1 -
I190 gregtech:gt.integrated_circuit 1 0 -
I191 TConstruct:heavyPlate 6 1 -
I192 gregtech:gt.metaitem.01 32323 0 -
I193 minecraft:lapis_block 0 1 -
I194 bartworks:BW_TieredGlass 0 1 -
I195 gregtech:gt.metaitem.01 32319 0 -
I196 GoodGenerator:highEnergyMixture 0 2 -
I197 gregtech:gt.metaitem.01 32303 0 -
I198 gregtech:gt.metaitem.01 32317 0 -
I199 gregtech:gt.metaitem.01 32301 0 -
I200 gregtech:gt.metaitem.01 32322 0 -
I201 gregtech:gt.metaitem.01 32324 0 -
I202 gregtech:gt.metaitem.01 32321 0 -
I203 gregtech:gt.metaitem.01 32318 0 -
I204 gregtech:gt.metaitem.01 32325 0 -
I205 dreamcraft:ShapeBoat 0 1 -
I206 Botania:bifrostPerm 0 1 -
I207 dreamcraft:MarshmallowFormMold 0 1 -
I208 dreamcraft:MoldFormBoots 0 1 -
I209 dreamcraft:MoldFormChestplate 0 1 -
I210 dreamcraft:MoldFormHelmet 0 1 -
I211 dreamcraft:MoldFormLeggings 0 1 -
I212 ggfab:gt.ggfab.d1 30 0 -
I213 ggfab:gt.ggfab.d1 31 0 -
I214 ggfab:gt.ggfab.d1 32 0 -
I215 ggfab:gt.ggfab.d1 33 0 -
I216 ggfab:gt.ggfab.d1 34 0 -
I217 ggfab:gt.ggfab.d1 35 0 -
I218 ggfab:gt.ggfab.d1 36 0 -
I219 ggfab:gt.ggfab.d1 37 0 -
I220 gregtech:gt.blockframes 132 1 -
I221 bartworks:BW_TieredGlass 6 1 -
I222 gregtech:gt.blockglass1 1 1 -
I223 gregtech:gt.blockglass1 2 1 -
I224 bartworks:BW_TieredGlass 8 1 -
I225 gregtech:gt.metaitem.01 32326 0 -
I226 gregtech:gt.metaitem.01 32327 0 -
I227 gregtech:gt.metaitem.01 32328 0 -
I228 gregtech:gt.metaitem.01 32329 0 -
I229 gregtech:gt.metaitem.01 32330 0 -
I230 etfuturum:netherite_block 0 1 -
I231 gregtech:gt.metaitem.01 11132 1 -
I232 gregtech:gt.metaitem.01 17132 1 -
I233 gregtech:gt.metaitem.01 18132 1 -
I234 gregtech:gt.metaitem.01 22132 1 -
I235 gregtech:gt.metaitem.01 23132 1 -
I236 gregtech:gt.metaitem.01 32320 0 -
I237 gregtech:gt.metaitem.01 25132 1 -
I238 gregtech:gt.metaitem.01 26132 1 -
I239 gregtech:gt.metaitem.01 27132 1 -
I240 gregtech:gt.metaitem.01 28132 1 -
I241 gregtech:gt.metaitem.01 29132 1 -
I242 dreamcraft:MoldFormPlate 0 1 -
I243 dreamcraft:MoldFormCasing 0 1 -
I244 dreamcraft:MoldFormGear 0 1 -
I245 dreamcraft:MoldFormCoinage 0 1 -
I246 dreamcraft:MoldFormBottle 0 1 -
I247 dreamcraft:MoldFormIngot 0 1 -
I248 dreamcraft:MoldFormBall 0 1 -
I249 dreamcraft:MoldFormBlock 0 1 -
I250 dreamcraft:MoldFormNuggets 0 1 -
I251 dreamcraft:MoldFormBuns 0 1 -
I252 dreamcraft:MoldFormBread 0 1 -
I253 dreamcraft:MoldFormBaguette 0 1 -
I254 dreamcraft:MoldFormCylinder 0 1 -
I255 dreamcraft:MoldFormAnvil 0 1 -
I256 dreamcraft:MoldFormName 0 1 -
I257 dreamcraft:MoldFormArrowHead 0 1 -
I258 dreamcraft:MoldFormSmallGear 0 1 -
I259 dreamcraft:MoldFormStick 0 1 -
I260 dreamcraft:MoldFormBolt 0 1 -
I261 dreamcraft:MoldFormRound 0 1 -
I262 dreamcraft:MoldFormScrew 0 1 -
I263 dreamcraft:MoldFormRing 0 1 -
I264 dreamcraft:MoldFormStickLong 0 1 -
I265 dreamcraft:MoldFormRotor 0 1 -
I266 dreamcraft:MoldFormTurbineBlade 0 1 -
I267 dreamcraft:MoldFormPipeTiny 0 1 -
I268 dreamcraft:MoldFormPipeSmall 0 1 -
I269 dreamcraft:MoldFormPipeMedium 0 1 -
I270 dreamcraft:MoldFormPipeLarge 0 1 -
I271 dreamcraft:MoldFormPipeHuge 0 1 -
I272 dreamcraft:MoldFormDrillHead 0 1 -
I273 dreamcraft:ShapePlate 0 1 -
I274 dreamcraft:ShapeRod 0 1 -
I275 dreamcraft:ShapeBolt 0 1 -
I276 dreamcraft:ShapeRing 0 1 -
I277 dreamcraft:ShapeCell 0 1 -
I278 dreamcraft:ShapeIngot 0 1 -
I279 dreamcraft:ShapeCasing 0 1 -
I280 dreamcraft:ShapeTinyPipe 0 1 -
I281 dreamcraft:ShapeSmallPipe 0 1 -
I282 dreamcraft:ShapeNormalPipe 0 1 -
I283 dreamcraft:ShapeLargePipe 0 1 -
I284 dreamcraft:ShapeHugePipe 0 1 -
I285 dreamcraft:ShapeBlock 0 1 -
I286 dreamcraft:ShapeSwordBlade 0 1 -
I287 dreamcraft:ShapePickaxeHead 0 1 -
I288 dreamcraft:ShapeShovelHead 0 1 -
I289 dreamcraft:ShapeAxeHead 0 1 -
I290 dreamcraft:ShapeHoeHead 0 1 -
I291 dreamcraft:ShapeHammerHead 0 1 -
I292 dreamcraft:ShapeFileHead 0 1 -
I293 dreamcraft:ShapeSawBlade 0 1 -
I294 dreamcraft:ShapeGear 0 1 -
I295 dreamcraft:ShapeBottle 0 1 -
I296 dreamcraft:ShapeRotor 0 1 -
I297 dreamcraft:ShapeSmallGear 0 1 -
I298 dreamcraft:ShapeTurbineBlade 0 1 -
I299 dreamcraft:ShapeDrillHead 0 1 -
I300 gregtech:gt.metaitem.01 32302 0 -
I301 gregtech:gt.metaitem.02 18132 1 -
I302 gregtech:gt.metaitem.02 20132 1 -
I303 gregtech:gt.metaitem.02 21132 1 -
I304 gregtech:gt.metaitem.02 22132 1 -
I305 gregtech:gt.metaitem.02 31132 1 -
I306 gregtech:gt.metaitem.01 32313 0 -
I307 gregtech:gt.metaitem.01 32331 0 -
I308 gregtech:gt.metaitem.03 32194 0 -
I309 gregtech:gt.metaitem.03 32276 1 -
I310 gregtech:gt.metaitem.03 6132 1 -
I311 gtnhlanth:item.mm_lattice 0 4 -
I312 gregtech:gt.metaitem.01 32305 0 -
I313 gregtech:gt.metaitem.01 32406 1 -
I314 gregtech:gt.metaitem.01 32407 1 -
I315 gregtech:gt.metaitem.01 32415 1 -
T38 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c010c0c00a7c41b8d1f000000
T39 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c060c0c00870fccc51f000000
T40 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c071918006016ca711f000000
T41 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c090c0c00372170a91f000000
T42 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c0c0c0c0017eaa7e11f000000
T43 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c0e0c0c00d7673d911f000000
T44 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c110c0c001f9508831f000000
T24 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c13181800e752b41c1f000000
T25 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c13191800d038761d1f000000
T45 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c150c0c00ffd345bb1f000000
T46 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c1a0c0c004ffdf9d71f000000
T47 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c1b1818000714f9241f000000
T48 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c1b191800307e3b251f000000
T49 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c250c0c009b2a5fb21f000000
T50 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c27181800ef2d1b7e1f000000
T16 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c290c0c00eb8979ae1f000000
T51 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c2a0c0c002b04e3de1f000000
T52 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c2d0c0c004b599b071f000000
T13 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c2e0c0c000bcf34961f000000
T53 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c310c0c00c33d01841f000000
T6 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c331818005f03a7121f000000
T54 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c350c0c00237b4cbc1f000000
T55 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c390c0c0053d86aa01f000000
T56 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c3b191800882f282b1f000000
T57 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c3c0c0c007313bde81f000000
T58 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c3d0c0c00f30888091f000000
T59 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c3e0c0c00b39e27981f000000
T35 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c400c00e9db48c61f000000
T60 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c410c0c00c9109f8e1f000000
T61 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c450c0c002956d2b61f000000
T62 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c471818008bd401771f000000
T63 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c47191800bcbec3761f000000
T64 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c490c0c0059f5f4aa1f000000
T65 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c4e0c0c00b9b3b9921f000000
T66 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c510c0c0071418c801f000000
T67 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c520c0c00b1cc16f01f000000
T28 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c531818003bfabd1b1f000000
T68 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c531918000c907f1a1f000000
T69 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c550c0c009107c1b81f000000
T70 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c5b181800dbbcf0231f000000
T71 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c5b191800ecd632221f000000
T72 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c5c0c0c00c16f30ec1f000000
T73 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c610c0c0015b896891f000000
T74 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c650c0c00f5fedbb11f000000
T5 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c67181800338512791f000000
T7 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c6719180004efd0781f000000
T75 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c690c0c00855dfdad1f000000
T76 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c6a0c0c0045d067dd1f000000
T77 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c6b181800134ec5311f000000
T78 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c710c0c00ade985871f000000
T36 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c760c0c008d2252cf1f000000
T79 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c7a0c0c00fd8174d31f000000
T80 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c7b1918005487212c1f000000
T81 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c7c0c0c001dc739eb1f000000
T82 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c7e0c0c00dd4aa39b1f000000
T83 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c820c0c00502343fc1f000000
T84 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c850c0c0070e894b41f000000
T85 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c860c0c00b0650ec41f000000
T86 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c8718180039a88c731f000000
T87 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c890c0c00004bb2a81f000000
T88 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c8c0c0c00208065e01f000000
T27 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c93191800beecf21e1f000000
T89 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c950c0c00c8b987ba1f000000
T90 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c9b1918005eaabf261f000000
T91 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c9c0c0c0098d176ee1f000000
T92 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6c9d0c0c0018ca430f1f000000
T93 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6ca50c0c00ac409db31f000000
T20 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6ca60c0c006ccd07c31f000000
T94 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6caa0c0c001c6e21df1f000000
T95 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cab181800a13248351f000000
T96 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cab19180096588a341f000000
T97 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cae0c0c003ca5f6971f000000
T98 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cb10c0c00f457c3851f000000
T99 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cb50c0c0014118ebd1f000000
T37 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cb60c0c00d49c14cd1f000000
T100 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cbb191800e6fbac281f000000
T101 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cbc0c0c0044797fe91f000000
T21 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cbd0c0c00c4624a081f000000
T102 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cc50c0c001e3c10b71f000000
T103 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cc60c0c00deb18ac71f000000
T104 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cc7181800e50085741f000000
T105 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cc7191800d26a47751f000000
T15 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cc90c0c006e9f36ab1f000000
T106 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cd50c0c00a66d03b91f000000
T107 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cd60c0c0066e099c91f000000
T108 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cdc0c0c00f605f2ed1f000000
T109 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6ce10c0c0022d254881f000000
T110 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6ce50c0c00c29419b01f000000
T8 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6ce71818005d51967a1f000000
T111 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cea0c0c0072baa5dc1f000000
T112 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6ceb1818007d9a41321f000000
T113 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cf10c0c009a8347861f000000
T114 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cfa0c0c00caebb6d21f000000
T115 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cfb1818000d39672e1f000000
T116 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cfb1918003a53a52f1f000000
T117 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cfc0c0c002aadfbea1f000000
T23 e36260e0626077294dccf14d2c6166e00492a945998939460c0c6cfd0c0c00aab6ce0b1f000000
T118 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac0f1818005995f05a1f000000
T119 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac0f1918006eff325b1f000000
T120 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac1f1818002936d6461f000000
T121 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac1f1918001e5c14471f000000
T122 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac2f191800d6ae21551f000000
T14 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac3f1818009167c5481f000000
T123 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac3f191800a60d07491f000000
T124 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac4f181800853df95d1f000000
T125 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac4f191800b2573b5c1f000000
T126 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac77181800ad8981771f000000
T127 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac771918009ae343761f000000
T10 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac7f1818004dcfcc4f1f000000
T9 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac7f1918007aa50e4e1f000000
T128 e36260e0626077294dccf14d2c6166e00492a945998939460c0cac8f181800374174591f000000
T129 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacaf1818008f1067571f000000
T130 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacaf191800b87aa5561f000000
T19 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacbf191800c8d9834a1f000000
T131 e36260e0626077294dccf14d2c6166e00492a945998939460c0caccf181800ebe97d5e1f000000
T132 e36260e0626077294dccf14d2c6166e00492a945998939460c0caccf191800dc83bf5f1f000000
T32 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacdf1818009b4a5b421f000000
T18 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacdf191800ac2099431f000000
T133 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacef18180053b86e501f000000
T134 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacef19180064d2ac511f000000
T135 e36260e0626077294dccf14d2c6166e00492a945998939460c0cacff19180014718a4d1f000000
T136 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0c020c0c00bb16ead81f000000
T137 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0c3c0c0c00af4cd6cd1f000000
T138 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0c420c0c00d5c26edb1f000000
T139 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0c4c0c0c00a56148c71f000000
T140 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0c6c0c0c0079c941c01f000000
T141 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0c7c0c0c00c19852ce1f000000
T142 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0cbc0c0c00982614cc1f000000
T143 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0cdc0c0c002a5a99c81f000000
T144 e36260e0626077294dccf14d2c6166e00492a945998939460c0c0cfc0c0c00f6f290cf1f000000
T145 e36260e0626077294dccf14d2c6166e00492a945998939460c0c8cd60c0c00dfd84e541f000000
T146 e36260e0626077294dccf14d2c6166e00492a945998939460c200906001d305bc91f000000
B0 7 136,137,138,139,140,141,142,143,144,145,146
B10 8 136,137,138,139,140,141,142,143,144,145,146
B11 9 136,137,138,139,140,141,142,143,144,145,146
B12 10 136,137,138,139,140,141,142,143,144,145,146
B13 11 136,137,138,139,140,141,142,143,144,145,146
B14 12 136,137,138,139,140,141,142,143,144,145,146
B1500 13 
B1501 14 
B1503 15 
B1504 16 
B1505 17 
B1506 18 
B1508 19 
B1509 20 
B1510 21 
B1511 22 
B1513 23 
B1514 24 
B1515 25 
B1518 26 
B1519 27 
B1520 28 
B1521 29 
B1524 30 
B1526 31 
B1527 32 
B1528 33 
B1529 34 
B1531 35 
B1532 36 
B1533 37 
B1535 38 
B1536 39 
B1537 40 
B1538 41 
B1544 42 
B1545 43 
B1546 44 
B1547 45 
B1548 46 
B1549 47 
B1550 48 
B1551 49 
B1553 50 
B1562 51 
B1563 52 
B1564 53 
B1565 54 
B1566 55 
B1567 56 
B1568 57 
B1572 58 
B1573 59 
B1574 60 
B1575 61 
B1576 62 
B1578 63 
B1579 64 
B1582 65 
B1583 66 
B1584 67 
B1585 68 
B1586 69 
B1587 70 
B1589 71 
B1590 72 
B1594 73 
B1595 74 
B1596 75 
B1597 76 
B1598 77 
B1599 78 
B15 79 136,137,138,139,140,141,142,143,144,145,146
B1600 80 
B1602 81 
B1604 82 
B1605 83 
B1611 84 
B1612 85 
B1613 86 
B1614 87 
B1615 88 
B1616 89 
B1618 90 
B1619 91 
B1620 92 
B1621 93 
B1622 94 
B1623 95 
B1624 96 
B1625 97 
B1626 98 
B1628 99 
B1629 100 
B1630 101 
B1631 102 
B1632 103 
B1633 104 
B1634 105 
B1635 106 
B1636 107 
B1638 108 
B1639 109 
B1640 110 
B1644 111 
B1646 112 
B1647 113 
B1648 114 
B1649 115 
B1650 116 
B1651 117 
B1652 118 
B1653 119 
B1654 120 
B1655 121 
B1656 122 
B1657 123 
B1658 124 
B1659 125 
B1660 126 
B1661 127 
B1668 128 
B1673 129 
B1676 130 
B1677 131 
B1679 132 
B1680 133 
B1681 134 
B1683 135 
B1684 136 
B1685 137 
B1688 138 
B1692 139 
B16 140 136,137,138,139,140,141,142,143,144,145,146
B1701 141 
B1703 142 
B1706 143 
B1707 144 
B1708 145 
B1710 146 
B1712 147 
B1713 148 
B1715 149 
B1716 150 
B1717 151 
B1721 152 
B1723 153 
B1725 154 
B1726 155 
B1727 156 
B1729 157 
B1730 158 
B1732 159 
B1733 160 
B1734 161 
B1735 162 
B1736 163 
B1737 164 
B1740 165 
B1741 166 
B1742 167 
B17 168 136,137,138,139,140,141,142,143,144,145,146
B18 169 136,137,138,139,140,141,142,143,144,145,146
B1 170 136,137,138,139,140,141,142,143,144,145,146
B201 171 136,137,138,139,140,141,142,143,144,145,146
B202 172 136,137,138,139,140,141,142,143,144,145,146
B203 173 136,137,138,139,140,141,142,143,144,145,146
B2 174 136,137,138,139,140,141,142,143,144,145,146
B314 175 136,137,138,139,140,141,142,143,144,145,146
B315 176 136,137,138,139,140,141,142,143,144,145,146
B316 177 136,137,138,139,140,141,142,143,144,145,146
B31 178 136,137,138,139,140,141,142,143,144,145,146
B3 179 136,137,138,139,140,141,142,143,144,145,146
B4 180 136,137,138,139,140,141,142,143,144,145,146
B500 181 136,137,138,139,140,141,142,143,144,145,146
B501 182 136,137,138,139,140,141,142,143,144,145,146
B5 183 136,137,138,139,140,141,142,143,144,145,146
B6 184 136,137,138,139,140,141,142,143,144,145,146
B7 185 136,137,138,139,140,141,142,143,144,145,146
B8 186 136,137,138,139,140,141,142,143,144,145,146
B9 187 136,137,138,139,140,141,142,143,144,145,146
@Avaritia:Resource
4 1 1 144 1 -
6 1 2 144 1 -
@Avaritia:Resource_Block
0 1 1 1296 2 -
@BiomesOPlenty:honeyBlock
0 1 3 1000 2 -
@BloodArsenal:blood_infused_iron_block
0 1 4 1296 2 -
@Botania:manaResource
0 1 5 144 1 -
14 1 6 144 1 -
17 1 5 16 3 -
18 1 7 16 3 -
19 1 8 16 3 -
4 1 7 144 1 -
7 1 8 144 1 -
@Botania:storage
0 1 5 1296 2 -
1 1 7 1296 2 -
2 1 8 1296 2 -
@DraconicEvolution:draconicBlock
0 1 9 1296 2 -
@DraconicEvolution:draconium
0 1 10 1296 2 -
@EMT:EMTItems
10 1 11 576 4 -
8 1 12 288 4 -
@EnderIO:blockDarkSteelAnvil
0 1 13 4464 5 -
@EnderIO:blockIngotStorage
0 1 14 1296 2 -
1 1 15 1296 2 -
2 1 16 1296 2 -
3 1 17 1296 2 -
4 1 18 1296 2 -
5 1 19 1296 2 -
6 1 13 1296 2 -
7 1 20 1296 2 -
8 1 21 1296 2 -
@EnderIO:blockIngotStorageEndergy
0 1 22 1296 2 -
1 1 23 1296 2 -
2 1 24 1296 2 -
3 1 25 1296 2 -
4 1 26 1296 2 -
5 1 27 1296 2 -
6 1 28 1296 2 -
@EnderIO:itemAlloy
6 1 13 144 1 -
@Forestry:honeyDrop
0 1 3 200 3 -
@GoodGenerator:enrichedNaquadahMass
0 1 29 72 4 -
@GoodGenerator:naquadahMass
0 1 30 72 4 -
@GoodGenerator:naquadriaMass
0 1 31 72 4 -
@HardcoreEnderExpansion:endium_ingot
0 1 32 144 1 -
@IC2:itemArmorRubBoots
0 1 11 720 6 -
@ProjRed|Exploration:projectred.exploration.stone
11 1 33 1296 2 -
@Railcraft:anvil
0 1 34 4464 5 -
@StevesCarts:BlockMetalStorage
0 1 35 1296 2 -
1 1 36 1296 2 -
2 1 37 1296 2 -
@TConstruct:MetalBlock
10 1 147 2250 2 -
1 1 148 1296 2 -
2 1 149 1296 2 -
7 1 150 1296 2 -
8 1 151 1296 2 -
@TConstruct:Smeltery
4 1 152 360 2 -
@TConstruct:SpeedBlock
0 1 153 16 188 -
0 9 107 48 189 -
0 9 153 144 189 -
@TConstruct:blankPattern
1 1 154 144 190 -
@TConstruct:materials
36 1 155 144 4 -
43 1 34 288 191 -
@TConstruct:strangeFood
1 1 156 160 4 -
@Thaumcraft:ItemNugget
6 1 157 16 3 -
7 1 114 16 3 -
@Thaumcraft:ItemResource
16 1 114 144 1 -
2 1 157 144 1 -
3 1 158 1000 4 -
@TwilightForest:item.fieryIngot
0 1 83 144 1 -
@TwilightForest:item.ironwoodIngot
0 1 60 144 1 -
@TwilightForest:item.knightMetal
0 1 66 144 1 -
@bartworks:BWPumpParts
0 1 159 288 192 -
@bartworks:BW_ItemBlocks
0 1 160 1296 193 -
@bartworks:BW_Machinery_Casings
0 1 161 1296 2 -
@bartworks:BW_TieredGlass
0 1 162 1296 2 -
10 1 163 1152 194 -
1 1 120 1152 194 -
2 1 123 1152 194 -
3 1 77 1152 194 -
4 1 128 1152 194 -
5 1 122 1152 194 -
6 1 132 1152 194 -
7 1 2 1152 194 -
8 1 164 1152 194 -
@bartworks:bw.werkstoffblocks.01
10022 1 90 1296 2 -
10023 1 165 1296 2 -
10053 1 71 1296 2 -
10082 1 166 1296 2 -
10083 1 167 1296 2 -
10084 1 168 1296 2 -
10096 1 169 1296 2 -
10097 1 100 1296 2 -
10098 1 170 1296 2 -
10099 1 80 1296 2 -
10101 1 115 1296 2 -
10102 1 116 1296 2 -
10103 1 171 1296 2 -
10104 1 40 1296 2 -
10105 1 86 1296 2 -
11503 1 127 1296 2 -
32237 1 172 1296 2 -
39 1 173 1296 2 -
40 1 174 1296 2 -
43 1 175 1296 2 -
64 1 95 1296 2 -
78 1 96 1296 2 -
88 1 77 1296 2 -
90 1 112 1296 2 -
96 1 48 1296 2 -
@bartworks:gt.bwMetaGeneratedbolt
10022 1 90 18 195 -
10024 1 70 18 195 -
10082 1 166 18 195 -
10083 1 167 18 195 -
10084 1 168 18 195 -
10085 1 56 18 195 -
10096 1 169 18 195 -
10097 1 100 18 195 -
10099 1 80 18 195 -
10101 1 115 18 195 -
10102 1 116 18 195 -
10103 1 171 18 195 -
10104 1 40 18 195 -
10105 1 86 18 195 -
10106 1 176 18 195 -
10109 1 62 18 195 -
10110 1 63 18 195 -
10111 1 104 18 195 -
10112 1 105 18 195 -
64 1 95 18 195 -
78 1 96 18 195 -
88 1 77 18 195 -
90 1 112 18 195 -
92 1 47 18 195 -
96 1 48 18 195 -
@bartworks:gt.bwMetaGenerateddust
10100 1 177 4000 196 -
11012 1 178 1000 190 -
11124 1 179 1000 190 -
63 1 180 1000 190 -
66 1 181 1000 190 -
@bartworks:gt.bwMetaGeneratedgearGt
10022 1 90 576 197 -
10024 1 70 576 197 -
10082 1 166 576 197 -
10083 1 167 576 197 -
10084 1 168 576 197 -
10085 1 56 576 197 -
10096 1 169 576 197 -
10097 1 100 576 197 -
10099 1 80 576 197 -
10101 1 115 576 197 -
10102 1 116 576 197 -
10103 1 171 576 197 -
10104 1 40 576 197 -
10105 1 86 576 197 -
10106 1 176 576 197 -
10109 1 62 576 197 -
10110 1 63 576 197 -
10111 1 104 576 197 -
10112 1 105 576 197 -
64 1 95 576 197 -
78 1 96 576 197 -
88 1 77 576 197 -
90 1 112 576 197 -
92 1 47 576 197 -
96 1 48 576 197 -
@bartworks:gt.bwMetaGeneratedgearGtSmall
10022 1 90 144 198 -
10024 1 70 144 198 -
10082 1 166 144 198 -
10083 1 167 144 198 -
10084 1 168 144 198 -
10085 1 56 144 198 -
10096 1 169 144 198 -
10097 1 100 144 198 -
10099 1 80 144 198 -
10101 1 115 144 198 -
10102 1 116 144 198 -
10103 1 171 144 198 -
10104 1 40 144 198 -
10105 1 86 144 198 -
10106 1 176 144 198 -
10109 1 62 144 198 -
10110 1 63 144 198 -
10111 1 104 144 198 -
10112 1 105 144 198 -
64 1 95 144 198 -
78 1 96 144 198 -
88 1 77 144 198 -
90 1 112 144 198 -
92 1 47 144 198 -
96 1 48 144 198 -
@bartworks:gt.bwMetaGeneratedingot
10022 1 90 144 1 -
10024 1 70 144 1 -
10053 1 71 144 1 -
10082 1 166 144 1 -
10083 1 167 144 1 -
10084 1 168 144 1 -
10085 1 56 144 1 -
10096 1 169 144 1 -
10097 1 100 144 1 -
10098 1 170 144 1 -
10099 1 80 144 1 -
10101 1 115 144 1 -
10102 1 116 144 1 -
10103 1 171 144 1 -
10104 1 40 144 1 -
10105 1 86 144 1 -
10106 1 176 144 1 -
10109 1 62 144 1 -
10110 1 63 144 1 -
10111 1 104 144 1 -
10112 1 105 144 1 -
11503 1 127 144 1 -
32237 1 172 144 1 -
39 1 173 144 1 -
40 1 174 144 1 -
43 1 175 144 1 -
64 1 95 144 1 -
78 1 96 144 1 -
88 1 77 144 1 -
90 1 112 144 1 -
92 1 47 144 1 -
96 1 48 144 1 -
@bartworks:gt.bwMetaGeneratednugget
10022 1 90 16 3 -
10024 1 70 16 3 -
10053 1 71 16 3 -
10082 1 166 16 3 -
10083 1 167 16 3 -
10084 1 168 16 3 -
10085 1 56 16 3 -
10096 1 169 16 3 -
10097 1 100 16 3 -
10098 1 170 16 3 -
10099 1 80 16 3 -
10101 1 115 16 3 -
10102 1 116 16 3 -
10103 1 171 16 3 -
10104 1 40 16 3 -
10105 1 86 16 3 -
10106 1 176 16 3 -
10109 1 62 16 3 -
10110 1 63 16 3 -
10111 1 104 16 3 -
10112 1 105 16 3 -
11503 1 127 16 3 -
32237 1 172 16 3 -
39 1 173 16 3 -
40 1 174 16 3 -
43 1 175 16 3 -
64 1 95 16 3 -
78 1 96 16 3 -
88 1 77 16 3 -
90 1 112 16 3 -
92 1 47 16 3 -
96 1 48 16 3 -
@bartworks:gt.bwMetaGeneratedplate
10022 1 90 144 199 -
10024 1 70 144 199 -
10053 1 71 144 199 -
10082 1 166 144 199 -
10083 1 167 144 199 -
10084 1 168 144 199 -
10085 1 56 144 199 -
10096 1 169 144 199 -
10097 1 100 144 199 -
10099 1 80 144 199 -
10101 1 115 144 199 -
10102 1 116 144 199 -
10103 1 171 144 199 -
10104 1 40 144 199 -
10105 1 86 144 199 -
10106 1 176 144 199 -
10109 1 62 144 199 -
10110 1 63 144 199 -
10111 1 104 144 199 -
10112 1 105 144 199 -
32237 1 172 144 199 -
39 1 173 144 199 -
40 1 174 144 199 -
64 1 95 144 199 -
78 1 96 144 199 -
88 1 77 144 199 -
90 1 112 144 199 -
92 1 47 144 199 -
96 1 48 144 199 -
@bartworks:gt.bwMetaGeneratedring
10022 1 90 36 200 -
10024 1 70 36 200 -
10082 1 166 36 200 -
10083 1 167 36 200 -
10084 1 168 36 200 -
10085 1 56 36 200 -
10096 1 169 36 200 -
10097 1 100 36 200 -
10099 1 80 36 200 -
10101 1 115 36 200 -
10102 1 116 36 200 -
10103 1 171 36 200 -
10104 1 40 36 200 -
10105 1 86 36 200 -
10106 1 176 36 200 -
10109 1 62 36 200 -
10110 1 63 36 200 -
10111 1 104 36 200 -
10112 1 105 36 200 -
64 1 95 36 200 -
78 1 96 36 200 -
88 1 77 36 200 -
90 1 112 36 200 -
92 1 47 36 200 -
96 1 48 36 200 -
@bartworks:gt.bwMetaGeneratedrotor
10022 1 90 612 201 -
10024 1 70 612 201 -
10082 1 166 612 201 -
10083 1 167 612 201 -
10084 1 168 612 201 -
10085 1 56 612 201 -
10096 1 169 612 201 -
10097 1 100 612 201 -
10099 1 80 612 201 -
10101 1 115 612 201 -
10102 1 116 612 201 -
10103 1 171 612 201 -
10104 1 40 612 201 -
10105 1 86 612 201 -
10106 1 176 612 201 -
10109 1 62 612 201 -
10110 1 63 612 201 -
10111 1 104 612 201 -
10112 1 105 612 201 -
64 1 95 612 201 -
78 1 96 612 201 -
88 1 77 612 201 -
90 1 112 612 201 -
92 1 47 612 201 -
96 1 48 612 201 -
@bartworks:gt.bwMetaGeneratedscrew
10022 1 90 18 202 -
10024 1 70 18 202 -
10082 1 166 18 202 -
10083 1 167 18 202 -
10084 1 168 18 202 -
10085 1 56 18 202 -
10096 1 169 18 202 -
10097 1 100 18 202 -
10099 1 80 18 202 -
10101 1 115 18 202 -
10102 1 116 18 202 -
10103 1 171 18 202 -
10104 1 40 18 202 -
10105 1 86 18 202 -
10106 1 176 18 202 -
10109 1 62 18 202 -
10110 1 63 18 202 -
10111 1 104 18 202 -
10112 1 105 18 202 -
64 1 95 18 202 -
78 1 96 18 202 -
88 1 77 18 202 -
90 1 112 18 202 -
92 1 47 18 202 -
96 1 48 18 202 -
@bartworks:gt.bwMetaGeneratedstick
10022 1 90 72 203 -
10024 1 70 72 203 -
10053 1 71 72 203 -
10082 1 166 72 203 -
10083 1 167 72 203 -
10084 1 168 72 203 -
10085 1 56 72 203 -
10096 1 169 72 203 -
10097 1 100 72 203 -
10099 1 80 72 203 -
10101 1 115 72 203 -
10102 1 116 72 203 -
10103 1 171 72 203 -
10104 1 40 72 203 -
10105 1 86 72 203 -
10106 1 176 72 203 -
10109 1 62 72 203 -
10110 1 63 72 203 -
10111 1 104 72 203 -
10112 1 105 72 203 -
39 1 173 72 203 -
64 1 95 72 203 -
78 1 96 72 203 -
88 1 77 72 203 -
90 1 112 72 203 -
92 1 47 72 203 -
96 1 48 72 203 -
@bartworks:gt.bwMetaGeneratedstickLong
10022 1 90 144 192 -
10024 1 70 144 192 -
10053 1 71 144 192 -
10082 1 166 144 192 -
10083 1 167 144 192 -
10084 1 168 144 192 -
10085 1 56 144 192 -
10096 1 169 144 192 -
10097 1 100 144 192 -
10099 1 80 144 192 -
10101 1 115 144 192 -
10102 1 116 144 192 -
10103 1 171 144 192 -
10104 1 40 144 192 -
10105 1 86 144 192 -
10106 1 176 144 192 -
10109 1 62 144 192 -
10110 1 63 144 192 -
10111 1 104 144 192 -
10112 1 105 144 192 -
39 1 173 144 192 -
64 1 95 144 192 -
78 1 96 144 192 -
88 1 77 144 192 -
90 1 112 144 192 -
92 1 47 144 192 -
96 1 48 144 192 -
@bartworks:gt.bwMetaGeneratedturbineBlade
10022 1 90 864 204 -
10024 1 70 864 204 -
10085 1 56 864 204 -
10096 1 169 864 204 -
10097 1 100 864 204 -
10106 1 176 864 204 -
10109 1 62 864 204 -
10110 1 63 864 204 -
10111 1 104 864 204 -
10112 1 105 864 204 -
32 1 182 864 204 -
88 1 77 864 204 -
90 1 112 864 204 -
92 1 47 864 204 -
96 1 48 864 204 -
@dreamcraft:BlackPlutonium
0 1 89 1296 2 -
@dreamcraft:CallistoColdIce
0 1 69 1296 2 -
@dreamcraft:ExtruderShapeBoat
0 1 34 576 205 -
@dreamcraft:Gaia
0 1 6 1296 206 -
@dreamcraft:Ledox
0 1 74 1296 2 -
@dreamcraft:LongObsidianRod
0 1 183 144 192 -
@dreamcraft:MarshmallowForm
0 1 34 576 207 -
@dreamcraft:MoldBoots
0 1 34 576 208 -
@dreamcraft:MoldChestplate
0 1 34 576 209 -
@dreamcraft:MoldHelmet
0 1 34 576 210 -
@dreamcraft:MoldLeggings
0 1 34 576 211 -
@dreamcraft:MysteriousCrystalBlock
0 1 58 1296 2 -
@dreamcraft:Mytryl
0 1 45 1296 2 -
@dreamcraft:Quantinum
0 1 110 1296 2 -
@dreamcraft:ReinforcedGlassPlate
0 1 184 144 199 -
@ggfab:gt.ggfab.d1
0 32 133 576 212 -
0 40 123 18 212 -
0 60 61 36 212 -
0 64 102 18 212 -
0 64 34 144 212 -
1 32 133 3456 213 -
1 40 123 108 213 -
1 60 61 216 213 -
1 64 102 110 213 -
1 64 34 864 213 -
2 64 102 3 214 -
2 64 133 216 214 -
2 64 34 27 214 -
2 64 123 5 214 -
2 64 61 7 214 -
3 32 133 1188 215 -
3 64 102 38 215 -
3 64 34 297 215 -
3 64 123 59 215 -
3 64 61 79 215 -
4 32 133 1728 216 -
4 40 123 54 216 -
4 60 61 108 216 -
4 64 102 55 216 -
4 64 34 432 216 -
5 32 11 864 217 -
5 64 185 432 217 -
5 64 186 432 217 -
6 32 133 288 218 -
6 40 123 9 218 -
6 60 61 18 218 -
6 64 102 9 218 -
6 64 34 72 218 -
7 32 133 288 219 -
7 40 123 9 219 -
7 60 61 18 219 -
7 64 102 9 219 -
7 64 34 72 219 -
@gregtech:gt.Volumetric_Flask
0 1 162 144 4 e362606066e0704e2c484cce2ca904725e3000001df19ac413000000
@gregtech:gt.blockconcretes
8 1 187 144 2 -
@gregtech:gt.blockframes
174 1 188 288 220 -
@gregtech:gt.blockgem1
10 1 189 1296 2 -
@gregtech:gt.blockgem3
1 1 190 1296 2 -
5 1 191 1296 2 -
@gregtech:gt.blockglass1
10 1 184 144 2 -
1 1 192 576 221 -
2 1 2 144 222 -
3 1 193 1000 223 -
4 1 194 1152 224 -
@gregtech:gt.blockgranites
0 1 195 144 2 -
8 1 196 144 2 -
@gregtech:gt.blockmachines
30500 1 197 72 225 -
30501 1 197 144 226 -
30502 1 197 432 227 -
30503 1 197 864 228 -
30504 1 197 1728 229 -
30700 1 198 72 225 -
30701 1 198 144 226 -
30702 1 198 432 227 -
30703 1 198 864 228 -
30704 1 198 1728 229 -
30705 1 199 72 225 -
30706 1 199 144 226 -
30707 1 199 432 227 -
30708 1 199 864 228 -
30709 1 199 1728 229 -
30710 1 200 72 225 -
30711 1 200 144 226 -
30712 1 200 432 227 -
30713 1 200 864 228 -
30714 1 200 1728 229 -
30715 1 114 72 225 -
30716 1 114 144 226 -
30717 1 114 432 227 -
30718 1 114 864 228 -
30719 1 114 1728 229 -
30720 1 201 72 225 -
30721 1 201 144 226 -
30722 1 201 432 227 -
30723 1 201 864 228 -
30724 1 201 1728 229 -
30725 1 202 72 225 -
30726 1 202 144 226 -
30727 1 202 432 227 -
30728 1 202 864 228 -
30729 1 202 1728 229 -
30730 1 203 72 225 -
30731 1 203 144 226 -
30732 1 203 432 227 -
30733 1 203 864 228 -
30734 1 203 1728 229 -
30735 1 204 72 225 -
30736 1 204 144 226 -
30737 1 204 432 227 -
30738 1 204 864 228 -
30739 1 204 1728 229 -
30740 1 205 72 225 -
30741 1 205 144 226 -
30742 1 205 432 227 -
30743 1 205 864 228 -
30744 1 205 1728 229 -
30745 1 206 72 225 -
30746 1 206 144 226 -
30747 1 206 432 227 -
30748 1 206 864 228 -
30749 1 206 1728 229 -
30750 1 207 72 225 -
30751 1 207 144 226 -
30752 1 207 432 227 -
30753 1 207 864 228 -
30754 1 207 1728 229 -
30755 1 121 72 225 -
30756 1 121 144 226 -
30757 1 121 432 227 -
30758 1 121 864 228 -
30759 1 121 1728 229 -
30760 1 13 72 225 -
30761 1 13 144 226 -
30762 1 13 432 227 -
30763 1 13 864 228 -
30764 1 13 1728 229 -
30770 1 208 72 225 -
30771 1 208 144 226 -
30772 1 208 432 227 -
30773 1 208 864 228 -
30774 1 208 1728 229 -
30995 1 168 72 225 -
30996 1 168 144 226 -
30997 1 168 432 227 -
30998 1 168 864 228 -
30999 1 168 1728 229 -
5110 1 209 72 225 -
5111 1 209 144 226 -
5112 1 209 432 227 -
5113 1 209 864 228 -
5114 1 209 1728 229 -
5120 1 210 72 225 -
5121 1 210 144 226 -
5122 1 210 432 227 -
5123 1 210 864 228 -
5124 1 210 1728 229 -
5130 1 34 72 225 -
5131 1 34 144 226 -
5132 1 34 432 227 -
5133 1 34 864 228 -
5134 1 34 1728 229 -
5140 1 59 72 225 -
5141 1 59 144 226 -
5142 1 59 432 227 -
5143 1 59 864 228 -
5144 1 59 1728 229 -
5150 1 120 72 225 -
5151 1 120 144 226 -
5152 1 120 432 227 -
5153 1 120 864 228 -
5154 1 120 1728 229 -
5160 1 123 72 225 -
5161 1 123 144 226 -
5162 1 123 432 227 -
5163 1 123 864 228 -
5164 1 123 1728 229 -
5170 1 211 72 225 -
5171 1 211 144 226 -
5172 1 211 432 227 -
5173 1 211 864 228 -
5174 1 211 1728 229 -
5180 1 212 72 225 -
5181 1 212 144 226 -
5182 1 212 432 227 -
5183 1 212 864 228 -
5184 1 212 1728 229 -
5190 1 117 72 225 -
5191 1 117 144 226 -
5192 1 117 432 227 -
5193 1 117 864 228 -
5194 1 117 1728 229 -
5200 1 76 72 225 -
5201 1 76 144 226 -
5202 1 76 432 227 -
5203 1 76 864 228 -
5204 1 76 1728 229 -
5210 1 132 72 225 -
5211 1 132 144 226 -
5212 1 132 432 227 -
5213 1 132 864 228 -
5214 1 132 1728 229 -
5230 1 58 72 225 -
5231 1 58 144 226 -
5232 1 58 432 227 -
5233 1 58 864 228 -
5234 1 58 1728 229 -
5240 1 9 72 225 -
5241 1 9 144 226 -
5242 1 9 432 227 -
5243 1 9 864 228 -
5244 1 9 1728 229 -
5250 1 2 72 225 -
5251 1 2 144 226 -
5252 1 2 432 227 -
5253 1 2 864 228 -
5254 1 2 1728 229 -
5280 1 213 72 225 -
5281 1 213 144 226 -
5282 1 213 432 227 -
5283 1 213 864 228 -
5284 1 213 1728 229 -
5300 1 214 72 225 -
5301 1 214 144 226 -
5302 1 214 432 227 -
5303 1 214 864 228 -
5304 1 214 1728 229 -
5310 1 164 72 225 -
5311 1 164 144 226 -
5312 1 164 432 227 -
5313 1 164 864 228 -
5314 1 164 1728 229 -
5589 1 153 72 225 -
5590 1 153 144 226 -
5591 1 153 432 227 -
5592 1 153 864 228 -
5593 1 153 1728 229 -
5600 1 154 72 225 -
5601 1 154 144 226 -
5602 1 154 432 227 -
5603 1 154 864 228 -
5604 1 154 1728 229 -
5610 1 107 72 225 -
5611 1 107 144 226 -
5612 1 107 432 227 -
5613 1 107 864 228 -
5614 1 107 1728 229 -
5620 1 130 72 225 -
5621 1 130 144 226 -
5622 1 130 432 227 -
5623 1 130 864 228 -
5624 1 130 1728 229 -
5630 1 122 72 225 -
5631 1 122 144 226 -
5632 1 122 432 227 -
5633 1 122 864 228 -
5634 1 122 1728 229 -
5650 1 101 72 225 -
5651 1 101 144 226 -
5652 1 101 432 227 -
5653 1 101 864 228 -
5654 1 101 1728 229 -
5660 1 89 72 225 -
5661 1 89 144 226 -
5662 1 89 432 227 -
5663 1 89 864 228 -
5664 1 89 1728 229 -
5670 1 215 72 225 -
5671 1 215 144 226 -
5672 1 215 432 227 -
5673 1 215 864 228 -
5674 1 215 1728 229 -
5680 1 216 72 225 -
5681 1 216 144 226 -
5682 1 216 432 227 -
5683 1 216 864 228 -
5684 1 216 1728 229 -
5690 1 217 432 227 -
5691 1 217 864 228 -
5692 1 217 1728 229 -
5700 1 218 432 227 -
5701 1 218 864 228 -
5702 1 218 1728 229 -
5710 1 219 432 227 -
5711 1 219 864 228 -
5712 1 219 1728 229 -
5720 1 126 432 227 -
5721 1 126 864 228 -
5722 1 126 1728 229 -
5730 1 110 72 225 -
5731 1 110 144 226 -
5732 1 110 432 227 -
5733 1 110 864 228 -
5734 1 110 1728 229 -
5760 1 220 72 225 -
5761 1 220 144 226 -
5762 1 220 432 227 -
5763 1 220 864 228 -
5764 1 220 1728 229 -
@gregtech:gt.blockmetal1
0 1 42 1296 2 -
10 1 78 1296 2 -
11 1 98 1296 2 -
12 1 113 1296 2 -
13 1 221 1296 2 -
14 1 87 1296 2 -
15 1 154 1296 2 -
1 1 126 1296 2 -
2 1 222 1296 2 -
4 1 223 1296 2 -
5 1 224 1296 2 -
6 1 225 1296 2 -
7 1 226 1296 2 -
8 1 227 1296 2 -
9 1 228 1296 2 -
@gregtech:gt.blockmetal2
0 1 210 1296 2 -
11 1 229 1296 2 -
12 1 108 1296 2 -
13 1 57 1296 2 -
14 1 230 1296 2 -
15 1 107 1296 2 -
1 1 231 1296 2 -
2 1 232 1296 2 -
3 1 118 1296 2 -
4 1 233 1296 2 -
5 1 219 1296 2 -
6 1 75 1296 2 -
7 1 234 1296 2 -
7 1 209 1296 2 -
8 1 235 1296 2 -
9 1 64 1296 2 -
@gregtech:gt.blockmetal3
0 1 101 1296 2 -
10 1 67 1296 2 -
11 1 43 1296 2 -
12 1 128 1296 2 -
14 1 60 1296 2 -
15 1 236 1296 2 -
1 1 117 1296 2 -
2 1 237 1296 2 -
3 1 201 1296 2 -
4 1 83 1296 2 -
5 1 238 1296 2 -
6 1 239 1296 2 -
7 1 240 1296 2 -
9 1 241 1296 2 -
@gregtech:gt.blockmetal4
0 1 66 1296 2 -
10 1 242 1296 2 -
11 1 125 1296 2 -
12 1 76 1296 2 -
13 1 111 1296 2 -
14 1 46 1296 2 -
15 1 243 1296 2 -
1 1 244 1296 2 -
2 1 208 1296 2 -
3 1 245 1296 2 -
4 1 65 1296 2 -
5 1 246 1296 2 -
6 1 124 1296 2 -
7 1 51 1296 2 -
8 1 94 1296 2 -
9 1 99 1296 2 -
@gregtech:gt.blockmetal5
0 1 131 1296 2 -
10 1 129 1296 2 -
11 1 97 1296 2 -
12 1 130 1296 2 -
13 1 247 1296 2 -
14 1 248 1296 2 -
15 1 249 1296 2 -
3 1 250 1296 2 -
4 1 218 1296 2 -
5 1 251 1296 2 -
6 1 252 1296 2 -
7 1 212 1296 2 -
8 1 103 1296 2 -
9 1 122 1296 2 -
@gregtech:gt.blockmetal6
0 1 253 1296 2 -
10 1 133 1296 2 -
11 1 254 1296 2 -
12 1 59 1296 2 -
13 1 34 1296 2 -
15 1 255 1296 2 -
1 1 256 1296 2 -
2 1 41 1296 2 -
3 1 53 1296 2 -
4 1 257 1296 2 -
5 1 258 1296 2 -
6 1 259 1296 2 -
7 1 109 1296 2 -
8 1 44 1296 2 -
9 1 260 1296 2 -
@gregtech:gt.blockmetal7
0 1 261 1296 2 -
10 1 79 1296 2 -
11 1 121 1296 2 -
12 1 123 1296 2 -
13 1 38 1296 2 -
14 1 262 1296 2 -
15 1 263 1296 2 -
1 1 264 1296 2 -
2 1 182 1296 2 -
3 1 265 1296 2 -
4 1 157 1296 2 -
5 1 134 1296 2 -
6 1 266 1296 2 -
7 1 153 1296 2 -
8 1 82 1296 2 -
9 1 120 1296 2 -
@gregtech:gt.blockmetal8
0 1 267 1296 2 -
10 1 49 1296 2 -
11 1 93 1296 2 -
15 1 73 1296 2 -
1 1 268 1296 2 -
3 1 269 1296 2 -
4 1 270 1296 2 -
5 1 271 1296 2 -
6 1 272 1296 2 -
7 1 84 1296 2 -
8 1 61 1296 2 -
9 1 102 1296 2 -
@gregtech:gt.blockmetal9
12 1 273 1296 2 -
14 1 188 1296 230 -
1 1 274 1296 2 -
2 1 275 1296 2 -
5 1 54 1296 2 -
@gregtech:gt.metaitem.01
11006 1 276 144 1 -
11008 1 227 144 1 -
11018 1 246 144 1 -
11019 1 126 144 1 -
11020 1 260 144 1 -
11025 1 277 144 1 -
11027 1 259 144 1 -
11028 1 120 144 1 -
11029 1 267 144 1 -
11030 1 118 144 1 -
11031 1 124 144 1 -
11033 1 219 144 1 -
11034 1 218 144 1 -
11035 1 234 144 1 -
11035 1 209 144 1 -
11036 1 272 144 1 -
11037 1 239 144 1 -
11039 1 224 144 1 -
11043 1 257 144 1 -
11044 1 278 144 1 -
11045 1 270 144 1 -
11047 1 251 144 1 -
11048 1 125 144 1 -
11052 1 129 144 1 -
11054 1 133 144 1 -
11056 1 241 144 1 -
11057 1 153 144 1 -
11058 1 223 144 1 -
11059 1 182 144 1 -
11062 1 231 144 1 -
11063 1 279 144 1 -
11064 1 244 144 1 -
11065 1 232 144 1 -
11066 1 249 144 1 -
11067 1 131 144 1 -
11068 1 253 144 1 -
11069 1 258 144 1 -
11070 1 201 144 1 -
11071 1 238 144 1 -
11072 1 265 144 1 -
11073 1 230 144 1 -
11074 1 240 144 1 -
11075 1 237 144 1 -
11076 1 266 144 1 -
11077 1 269 144 1 -
11078 1 245 144 1 -
11080 1 264 144 1 -
11081 1 121 144 1 -
11083 1 122 144 1 -
11084 1 128 144 1 -
11085 1 130 144 1 -
11089 1 208 144 1 -
11090 1 228 144 1 -
11096 1 134 144 1 -
11097 1 263 144 1 -
11098 1 262 144 1 -
11100 1 247 144 1 -
11101 1 248 144 1 -
11103 1 222 144 1 -
11111 1 280 144 1 -
11112 1 281 144 1 -
11125 1 273 144 1 -
11129 1 132 144 1 -
11131 1 282 144 1 -
11134 1 283 144 1 -
11139 1 163 144 1 -
11141 1 284 144 1 -
11143 1 285 144 1 -
11147 1 286 144 1 -
11148 1 287 144 1 -
11149 1 288 144 1 -
11163 1 289 144 1 -
11174 1 188 144 231 -
11189 1 290 144 1 -
11190 1 291 144 1 -
11300 1 210 144 1 -
11301 1 154 144 1 -
11302 1 43 144 1 -
11303 1 107 144 1 -
11305 1 34 144 1 -
11306 1 59 144 1 -
11307 1 97 144 1 -
11308 1 256 144 1 -
11309 1 221 144 1 -
11310 1 235 144 1 -
11311 1 250 144 1 -
11312 1 236 144 1 -
11313 1 65 144 1 -
11314 1 254 144 1 -
11315 1 226 144 1 -
11316 1 123 144 1 -
11317 1 103 144 1 -
11318 1 261 144 1 -
11319 1 42 144 1 -
11320 1 101 144 1 -
11321 1 117 144 1 -
11323 1 67 144 1 -
11324 1 76 144 1 -
11325 1 111 144 1 -
11326 1 46 144 1 -
11327 1 243 144 1 -
11328 1 57 144 1 -
11329 1 79 144 1 -
11331 1 242 144 1 -
11333 1 225 144 1 -
11334 1 113 144 1 -
11335 1 64 144 1 -
11336 1 109 144 1 -
11337 1 44 144 1 -
11340 1 51 144 1 -
11341 1 94 144 1 -
11342 1 72 144 1 -
11343 1 75 144 1 -
11344 1 38 144 1 -
11348 1 41 144 1 -
11349 1 87 144 1 -
11350 1 255 144 1 -
11351 1 53 144 1 -
11352 1 98 144 1 -
11353 1 78 144 1 -
11357 1 268 144 1 -
11358 1 271 144 1 -
11359 1 252 144 1 -
11360 1 212 144 1 -
11361 1 233 144 1 -
11363 1 82 144 1 -
11365 1 14 144 1 -
11366 1 15 144 1 -
11367 1 16 144 1 -
11368 1 73 144 1 -
11369 1 18 144 1 -
11370 1 84 144 1 -
11371 1 61 144 1 -
11372 1 102 144 1 -
11373 1 49 144 1 -
11374 1 93 144 1 -
11378 1 19 144 1 -
11379 1 20 144 1 -
11380 1 81 144 1 -
11381 1 17 144 1 -
11382 1 148 144 1 -
11383 1 35 144 1 -
11384 1 36 144 1 -
11385 1 37 144 1 -
11386 1 149 144 1 -
11387 1 45 144 1 -
11388 1 89 144 1 -
11389 1 69 144 1 -
11390 1 74 144 1 -
11391 1 110 144 1 -
11392 1 106 144 1 -
11393 1 54 144 1 -
11394 1 52 144 1 -
11395 1 215 144 1 -
11398 1 58 144 1 -
11400 1 151 144 1 -
11401 1 21 144 1 -
11402 1 22 144 1 -
11403 1 23 144 1 -
11404 1 24 144 1 -
11405 1 25 144 1 -
11406 1 26 144 1 -
11407 1 27 144 1 -
11408 1 28 144 1 -
11470 1 292 144 1 -
11471 1 185 144 1 -
11472 1 293 144 1 -
11473 1 216 144 1 -
11485 1 88 144 1 -
11488 1 294 144 1 -
11489 1 39 144 1 -
11521 1 189 144 1 -
11529 1 190 144 1 -
11576 1 92 144 1 -
11581 1 164 144 1 -
11582 1 295 144 1 -
11585 1 296 144 1 -
11586 1 297 144 1 -
11588 1 214 144 1 -
11599 1 213 144 1 -
11610 1 298 144 1 -
11611 1 162 144 1 -
11613 1 161 144 1 -
11631 1 299 144 1 -
11635 1 186 144 1 -
11636 1 300 144 1 -
11649 1 217 144 1 -
11765 1 301 144 1 -
11772 1 275 144 1 -
11804 1 183 144 1 -
11829 1 229 144 1 -
11856 1 274 144 1 -
11868 1 99 144 1 -
11874 1 211 144 1 -
11880 1 11 144 1 -
11884 1 108 144 1 -
11912 1 55 144 1 -
11913 1 302 144 1 -
11951 1 85 144 1 -
11952 1 91 144 1 -
11956 1 303 144 1 -
11966 1 135 144 1 -
11974 1 304 144 1 -
11975 1 10 144 1 -
11976 1 9 144 1 -
11977 1 4 144 1 -
11978 1 68 144 1 -
11979 1 220 144 1 -
11980 1 305 144 1 -
11981 1 306 144 1 -
11984 1 307 144 1 -
11985 1 308 144 1 -
11986 1 309 144 1 -
11987 1 310 144 1 -
11988 1 311 144 1 -
11989 1 312 144 1 -
11990 1 313 144 1 -
11991 1 314 144 1 -
11992 1 315 144 1 -
17006 1 276 144 199 -
17008 1 227 144 199 -
17018 1 246 144 199 -
17019 1 126 144 199 -
17020 1 260 144 199 -
17025 1 277 144 199 -
17027 1 259 144 199 -
17028 1 120 144 199 -
17029 1 267 144 199 -
17030 1 118 144 199 -
17031 1 124 144 199 -
17032 1 160 144 199 -
17033 1 219 144 199 -
17034 1 218 144 199 -
17035 1 209 144 199 -
17036 1 272 144 199 -
17037 1 239 144 199 -
17039 1 224 144 199 -
17043 1 257 144 199 -
17044 1 278 144 199 -
17045 1 270 144 199 -
17047 1 251 144 199 -
17048 1 125 144 199 -
17052 1 129 144 199 -
17054 1 133 144 199 -
17056 1 241 144 199 -
17057 1 153 144 199 -
17058 1 223 144 199 -
17059 1 182 144 199 -
17062 1 231 144 199 -
17063 1 279 144 199 -
17064 1 244 144 199 -
17065 1 232 144 199 -
17066 1 249 144 199 -
17067 1 131 144 199 -
17068 1 253 144 199 -
17069 1 258 144 199 -
17070 1 201 144 199 -
17071 1 238 144 199 -
17072 1 265 144 199 -
17073 1 230 144 199 -
17074 1 240 144 199 -
17075 1 237 144 199 -
17076 1 266 144 199 -
17077 1 269 144 199 -
17078 1 245 144 199 -
17080 1 264 144 199 -
17081 1 121 144 199 -
17083 1 122 144 199 -
17084 1 128 144 199 -
17085 1 130 144 199 -
17086 1 119 144 199 -
17089 1 208 144 199 -
17090 1 228 144 199 -
17096 1 134 144 199 -
17097 1 263 144 199 -
17098 1 262 144 199 -
17100 1 247 144 199 -
17101 1 248 144 199 -
17103 1 222 144 199 -
17111 1 280 144 199 -
17112 1 281 144 199 -
17125 1 273 144 199 -
17129 1 132 144 199 -
17131 1 282 144 199 -
17134 1 283 144 199 -
17139 1 163 144 199 -
17141 1 284 144 199 -
17143 1 285 144 199 -
17147 1 286 144 199 -
17148 1 287 144 199 -
17149 1 288 144 199 -
17163 1 289 144 199 -
17174 1 188 144 232 -
17189 1 290 144 199 -
17190 1 291 144 199 -
17201 1 5 144 199 -
17202 1 7 144 199 -
17203 1 8 144 199 -
17205 1 6 144 199 -
17300 1 210 144 199 -
17301 1 154 144 199 -
17302 1 43 144 199 -
17303 1 107 144 199 -
17305 1 34 144 199 -
17306 1 59 144 199 -
17307 1 97 144 199 -
17308 1 256 144 199 -
17309 1 221 144 199 -
17310 1 235 144 199 -
17311 1 250 144 199 -
17312 1 236 144 199 -
17313 1 65 144 199 -
17314 1 254 144 199 -
17315 1 226 144 199 -
17316 1 123 144 199 -
17317 1 103 144 199 -
17318 1 261 144 199 -
17319 1 42 144 199 -
17320 1 101 144 199 -
17321 1 117 144 199 -
17323 1 67 144 199 -
17324 1 76 144 199 -
17325 1 111 144 199 -
17326 1 46 144 199 -
17327 1 243 144 199 -
17328 1 57 144 199 -
17329 1 79 144 199 -
17330 1 157 144 199 -
17331 1 242 144 199 -
17333 1 225 144 199 -
17334 1 113 144 199 -
17335 1 64 144 199 -
17336 1 109 144 199 -
17337 1 44 144 199 -
17338 1 60 144 199 -
17340 1 51 144 199 -
17341 1 94 144 199 -
17342 1 72 144 199 -
17343 1 75 144 199 -
17344 1 38 144 199 -
17346 1 83 144 199 -
17348 1 41 144 199 -
17349 1 87 144 199 -
17350 1 255 144 199 -
17351 1 53 144 199 -
17352 1 98 144 199 -
17353 1 78 144 199 -
17357 1 268 144 199 -
17358 1 271 144 199 -
17359 1 252 144 199 -
17360 1 212 144 199 -
17361 1 233 144 199 -
17362 1 66 144 199 -
17363 1 82 144 199 -
17364 1 13 144 199 -
17365 1 14 144 199 -
17366 1 15 144 199 -
17367 1 16 144 199 -
17368 1 73 144 199 -
17369 1 18 144 199 -
17370 1 84 144 199 -
17371 1 61 144 199 -
17372 1 102 144 199 -
17373 1 49 144 199 -
17374 1 93 144 199 -
17378 1 19 144 199 -
17379 1 20 144 199 -
17380 1 81 144 199 -
17381 1 17 144 199 -
17382 1 148 144 199 -
17383 1 35 144 199 -
17384 1 36 144 199 -
17385 1 37 144 199 -
17386 1 149 144 199 -
17387 1 45 144 199 -
17388 1 89 144 199 -
17389 1 69 144 199 -
17390 1 74 144 199 -
17391 1 110 144 199 -
17392 1 106 144 199 -
17393 1 54 144 199 -
17394 1 52 144 199 -
17395 1 215 144 199 -
17397 1 2 144 199 -
17398 1 58 144 199 -
17400 1 151 144 199 -
17401 1 21 144 199 -
17402 1 22 144 199 -
17403 1 23 144 199 -
17404 1 24 144 199 -
17405 1 25 144 199 -
17406 1 26 144 199 -
17407 1 27 144 199 -
17408 1 28 144 199 -
17470 1 292 144 199 -
17471 1 185 144 199 -
17472 1 293 144 199 -
17473 1 216 144 199 -
17485 1 88 144 199 -
17488 1 294 144 199 -
17489 1 39 144 199 -
17521 1 189 144 199 -
17529 1 190 144 199 -
17576 1 92 144 199 -
17581 1 164 144 199 -
17582 1 295 144 199 -
17585 1 296 144 199 -
17586 1 297 144 199 -
17588 1 214 144 199 -
17599 1 213 144 199 -
17610 1 298 144 199 -
17611 1 162 144 199 -
17613 1 161 144 199 -
17631 1 299 144 199 -
17635 1 186 144 199 -
17636 1 300 144 199 -
17649 1 217 144 199 -
17765 1 301 144 199 -
17770 1 32 144 199 -
17772 1 275 144 199 -
17804 1 183 144 199 -
17810 1 316 144 199 -
17811 1 317 144 199 -
17812 1 33 144 199 -
17829 1 229 144 199 -
17849 1 195 144 199 -
17850 1 196 144 199 -
17856 1 274 144 199 -
17868 1 99 144 199 -
17874 1 211 144 199 -
17880 1 11 144 199 -
17884 1 108 144 199 -
17890 1 159 144 199 -
17912 1 55 144 199 -
17913 1 302 144 199 -
17947 1 187 144 199 -
17951 1 85 144 199 -
17952 1 91 144 199 -
17956 1 303 144 199 -
17966 1 135 144 199 -
17970 1 114 144 199 -
17974 1 304 144 199 -
17975 1 10 144 199 -
17976 1 9 144 199 -
17977 1 4 144 199 -
17978 1 68 144 199 -
17979 1 220 144 199 -
17980 1 305 144 199 -
17981 1 306 144 199 -
17982 1 1 144 199 -
17984 1 307 144 199 -
17985 1 308 144 199 -
17986 1 309 144 199 -
17987 1 310 144 199 -
17988 1 311 144 199 -
17989 1 312 144 199 -
17990 1 313 144 199 -
17991 1 314 144 199 -
17992 1 315 144 199 -
18174 1 188 288 233 -
2009 1 318 144 190 -
2017 1 319 1000 4 -
22174 1 188 1296 234 -
23006 1 276 72 203 -
23008 1 227 72 203 -
23018 1 246 72 203 -
23019 1 126 72 203 -
23020 1 260 72 203 -
23025 1 277 72 203 -
23027 1 259 72 203 -
23028 1 120 72 203 -
23029 1 267 72 203 -
23030 1 118 72 203 -
23031 1 124 72 203 -
23032 1 160 72 203 -
23033 1 219 72 203 -
23034 1 218 72 203 -
23035 1 209 72 203 -
23036 1 272 72 203 -
23037 1 239 72 203 -
23039 1 224 72 203 -
23043 1 257 72 203 -
23044 1 278 72 203 -
23045 1 270 72 203 -
23047 1 251 72 203 -
23048 1 125 72 203 -
23052 1 129 72 203 -
23054 1 133 72 203 -
23056 1 241 72 203 -
23057 1 153 72 203 -
23058 1 223 72 203 -
23059 1 182 72 203 -
23062 1 231 72 203 -
23063 1 279 72 203 -
23064 1 244 72 203 -
23065 1 232 72 203 -
23066 1 249 72 203 -
23067 1 131 72 203 -
23068 1 253 72 203 -
23069 1 258 72 203 -
23070 1 201 72 203 -
23071 1 238 72 203 -
23072 1 265 72 203 -
23073 1 230 72 203 -
23074 1 240 72 203 -
23075 1 237 72 203 -
23076 1 266 72 203 -
23077 1 269 72 203 -
23078 1 245 72 203 -
23080 1 264 72 203 -
23081 1 121 72 203 -
23083 1 122 72 203 -
23084 1 128 72 203 -
23085 1 130 72 203 -
23086 1 119 72 203 -
23089 1 208 72 203 -
23090 1 228 72 203 -
23096 1 134 72 203 -
23097 1 263 72 203 -
23098 1 262 72 203 -
23100 1 247 72 203 -
23101 1 248 72 203 -
23103 1 222 72 203 -
23111 1 280 72 203 -
23112 1 281 72 203 -
23125 1 273 72 203 -
23129 1 132 72 203 -
23131 1 282 72 203 -
23134 1 283 72 203 -
23139 1 163 72 203 -
23141 1 284 72 203 -
23143 1 285 72 203 -
23147 1 286 72 203 -
23148 1 287 72 203 -
23149 1 288 72 203 -
23163 1 289 72 203 -
23174 1 188 72 235 -
23189 1 290 72 203 -
23190 1 291 72 203 -
23201 1 5 72 203 -
23202 1 7 72 203 -
23203 1 8 72 203 -
23205 1 6 72 203 -
23300 1 210 72 203 -
23301 1 154 72 203 -
23302 1 43 72 203 -
23303 1 107 72 203 -
23305 1 34 72 203 -
23306 1 59 72 203 -
23307 1 97 72 203 -
23308 1 256 72 203 -
23309 1 221 72 203 -
23310 1 235 72 203 -
23311 1 250 72 203 -
23312 1 236 72 203 -
23313 1 65 72 203 -
23314 1 254 72 203 -
23315 1 226 72 203 -
23316 1 123 72 203 -
23317 1 103 72 203 -
23318 1 261 72 203 -
23319 1 42 72 203 -
23320 1 101 72 203 -
23321 1 117 72 203 -
23323 1 67 72 203 -
23324 1 76 72 203 -
23325 1 111 72 203 -
23326 1 46 72 203 -
23327 1 243 72 203 -
23328 1 57 72 203 -
23329 1 79 72 203 -
23330 1 157 72 203 -
23331 1 242 72 203 -
23333 1 225 72 203 -
23334 1 113 72 203 -
23335 1 64 72 203 -
23336 1 109 72 203 -
23337 1 44 72 203 -
23338 1 60 72 203 -
23340 1 51 72 203 -
23341 1 94 72 203 -
23342 1 72 72 203 -
23343 1 75 72 203 -
23344 1 38 72 203 -
23346 1 83 72 203 -
23348 1 41 72 203 -
23349 1 87 72 203 -
23350 1 255 72 203 -
23351 1 53 72 203 -
23352 1 98 72 203 -
23353 1 78 72 203 -
23357 1 268 72 203 -
23358 1 271 72 203 -
23359 1 252 72 203 -
23360 1 212 72 203 -
23361 1 233 72 203 -
23362 1 66 72 203 -
23363 1 82 72 203 -
23364 1 13 72 203 -
23365 1 14 72 203 -
23366 1 15 72 203 -
23367 1 16 72 203 -
23368 1 73 72 203 -
23369 1 18 72 203 -
23370 1 84 72 203 -
23371 1 61 72 203 -
23372 1 102 72 203 -
23373 1 49 72 203 -
23374 1 93 72 203 -
23378 1 19 72 203 -
23379 1 20 72 203 -
23380 1 81 72 203 -
23381 1 17 72 203 -
23382 1 148 72 203 -
23383 1 35 72 203 -
23384 1 36 72 203 -
23385 1 37 72 203 -
23386 1 149 72 203 -
23387 1 45 72 203 -
23388 1 89 72 203 -
23389 1 69 72 203 -
23390 1 74 72 203 -
23391 1 110 72 203 -
23392 1 106 72 203 -
23393 1 54 72 203 -
23394 1 52 72 203 -
23395 1 215 72 203 -
23397 1 2 72 203 -
23398 1 58 72 203 -
23400 1 151 72 203 -
23401 1 21 72 203 -
23402 1 22 72 203 -
23403 1 23 72 203 -
23404 1 24 72 203 -
23405 1 25 72 203 -
23406 1 26 72 203 -
23407 1 27 72 203 -
23408 1 28 72 203 -
23470 1 292 72 203 -
23471 1 185 72 203 -
23472 1 293 72 203 -
23473 1 216 72 203 -
23485 1 88 72 203 -
23488 1 294 72 203 -
23489 1 39 72 203 -
23521 1 189 72 203 -
23529 1 190 72 203 -
23576 1 92 72 203 -
23581 1 164 72 203 -
23582 1 295 72 203 -
23585 1 296 72 203 -
23586 1 297 72 203 -
23588 1 214 72 203 -
23599 1 213 72 203 -
23610 1 298 72 203 -
23611 1 162 72 203 -
23613 1 161 72 203 -
23631 1 299 72 203 -
23635 1 186 72 203 -
23636 1 300 72 203 -
23649 1 217 72 203 -
23765 1 301 72 203 -
23770 1 32 72 203 -
23772 1 275 72 203 -
23804 1 183 72 203 -
23829 1 229 72 203 -
23856 1 274 72 203 -
23868 1 99 72 203 -
23874 1 211 72 203 -
23880 1 11 72 203 -
23884 1 108 72 203 -
23912 1 55 72 203 -
23913 1 302 72 203 -
23951 1 85 72 203 -
23952 1 91 72 203 -
23956 1 303 72 203 -
23966 1 135 72 203 -
23970 1 114 72 203 -
23974 1 304 72 203 -
23975 1 10 72 203 -
23976 1 9 72 203 -
23977 1 4 72 203 -
23978 1 68 72 203 -
23979 1 220 72 203 -
23980 1 305 72 203 -
23981 1 306 72 203 -
23982 1 1 72 203 -
23984 1 307 72 203 -
23985 1 308 72 203 -
23986 1 309 72 203 -
23987 1 310 72 203 -
23988 1 311 72 203 -
23989 1 312 72 203 -
23990 1 313 72 203 -
23991 1 314 72 203 -
23992 1 315 72 203 -
25006 1 276 16 236 -
25008 1 227 16 236 -
25018 1 246 16 236 -
25019 1 126 16 236 -
25020 1 260 16 236 -
25025 1 277 16 236 -
25027 1 259 16 236 -
25028 1 120 16 236 -
25029 1 267 16 236 -
25030 1 118 16 236 -
25031 1 124 16 236 -
25032 1 160 16 236 -
25033 1 219 16 236 -
25034 1 218 16 236 -
25035 1 209 16 236 -
25036 1 272 16 236 -
25037 1 239 16 236 -
25039 1 224 16 236 -
25043 1 257 16 236 -
25044 1 278 16 236 -
25045 1 270 16 236 -
25047 1 251 16 236 -
25048 1 125 16 236 -
25052 1 129 16 236 -
25054 1 133 16 236 -
25056 1 241 16 236 -
25057 1 153 16 236 -
25058 1 223 16 236 -
25059 1 182 16 236 -
25062 1 231 16 236 -
25063 1 279 16 236 -
25064 1 244 16 236 -
25065 1 232 16 236 -
25066 1 249 16 236 -
25067 1 131 16 236 -
25068 1 253 16 236 -
25069 1 258 16 236 -
25070 1 201 16 236 -
25071 1 238 16 236 -
25072 1 265 16 236 -
25073 1 230 16 236 -
25074 1 240 16 236 -
25075 1 237 16 236 -
25076 1 266 16 236 -
25077 1 269 16 236 -
25078 1 245 16 236 -
25080 1 264 16 236 -
25081 1 121 16 236 -
25083 1 122 16 236 -
25084 1 128 16 236 -
25085 1 130 16 236 -
25086 1 119 16 236 -
25089 1 208 16 236 -
25090 1 228 16 236 -
25096 1 134 16 236 -
25097 1 263 16 236 -
25098 1 262 16 236 -
25100 1 247 16 236 -
25101 1 248 16 236 -
25103 1 222 16 236 -
25111 1 280 16 236 -
25112 1 281 16 236 -
25125 1 273 16 236 -
25129 1 132 16 236 -
25131 1 282 16 236 -
25134 1 283 16 236 -
25139 1 163 16 236 -
25141 1 284 16 236 -
25143 1 285 16 236 -
25147 1 286 16 236 -
25148 1 287 16 236 -
25149 1 288 16 236 -
25163 1 289 16 236 -
25174 1 188 16 237 -
25189 1 290 16 236 -
25190 1 291 16 236 -
25201 1 5 16 236 -
25202 1 7 16 236 -
25203 1 8 16 236 -
25205 1 6 16 236 -
25300 1 210 16 236 -
25301 1 154 16 236 -
25302 1 43 16 236 -
25303 1 107 16 236 -
25305 1 34 16 236 -
25306 1 59 16 236 -
25307 1 97 16 236 -
25308 1 256 16 236 -
25309 1 221 16 236 -
25310 1 235 16 236 -
25311 1 250 16 236 -
25312 1 236 16 236 -
25313 1 65 16 236 -
25314 1 254 16 236 -
25315 1 226 16 236 -
25316 1 123 16 236 -
25317 1 103 16 236 -
25318 1 261 16 236 -
25319 1 42 16 236 -
25320 1 101 16 236 -
25321 1 117 16 236 -
25323 1 67 16 236 -
25324 1 76 16 236 -
25325 1 111 16 236 -
25326 1 46 16 236 -
25327 1 243 16 236 -
25328 1 57 16 236 -
25329 1 79 16 236 -
25330 1 157 16 236 -
25331 1 242 16 236 -
25333 1 225 16 236 -
25334 1 113 16 236 -
25335 1 64 16 236 -
25336 1 109 16 236 -
25337 1 44 16 236 -
25338 1 60 16 236 -
25340 1 51 16 236 -
25341 1 94 16 236 -
25342 1 72 16 236 -
25343 1 75 16 236 -
25344 1 38 16 236 -
25346 1 83 16 236 -
25348 1 41 16 236 -
25349 1 87 16 236 -
25350 1 255 16 236 -
25351 1 53 16 236 -
25352 1 98 16 236 -
25353 1 78 16 236 -
25357 1 268 16 236 -
25358 1 271 16 236 -
25359 1 252 16 236 -
25360 1 212 16 236 -
25361 1 233 16 236 -
25362 1 66 16 236 -
25363 1 82 16 236 -
25364 1 13 16 236 -
25365 1 14 16 236 -
25366 1 15 16 236 -
25367 1 16 16 236 -
25368 1 73 16 236 -
25369 1 18 16 236 -
25370 1 84 16 236 -
25371 1 61 16 236 -
25372 1 102 16 236 -
25373 1 49 16 236 -
25374 1 93 16 236 -
25378 1 19 16 236 -
25379 1 20 16 236 -
25380 1 81 16 236 -
25381 1 17 16 236 -
25382 1 148 16 236 -
25383 1 35 16 236 -
25384 1 36 16 236 -
25385 1 37 16 236 -
25386 1 149 16 236 -
25387 1 45 16 236 -
25388 1 89 16 236 -
25389 1 69 16 236 -
25390 1 74 16 236 -
25391 1 110 16 236 -
25392 1 106 16 236 -
25393 1 54 16 236 -
25394 1 52 16 236 -
25395 1 215 16 236 -
25397 1 2 16 236 -
25398 1 58 16 236 -
25400 1 151 16 236 -
25401 1 21 16 236 -
25402 1 22 16 236 -
25403 1 23 16 236 -
25404 1 24 16 236 -
25405 1 25 16 236 -
25406 1 26 16 236 -
25407 1 27 16 236 -
25408 1 28 16 236 -
25470 1 292 16 236 -
25471 1 185 16 236 -
25472 1 293 16 236 -
25473 1 216 16 236 -
25485 1 88 16 236 -
25488 1 294 16 236 -
25489 1 39 16 236 -
25521 1 189 16 236 -
25529 1 190 16 236 -
25576 1 92 16 236 -
25581 1 164 16 236 -
25582 1 295 16 236 -
25585 1 296 16 236 -
25586 1 297 16 236 -
25588 1 214 16 236 -
25599 1 213 16 236 -
25610 1 298 16 236 -
25611 1 162 16 236 -
25613 1 161 16 236 -
25631 1 299 16 236 -
25635 1 186 16 236 -
25636 1 300 16 236 -
25649 1 217 16 236 -
25765 1 301 16 236 -
25770 1 32 16 236 -
25772 1 275 16 236 -
25804 1 183 16 236 -
25829 1 229 16 236 -
25856 1 274 16 236 -
25868 1 99 16 236 -
25874 1 211 16 236 -
25880 1 11 16 236 -
25884 1 108 16 236 -
25912 1 55 16 236 -
25913 1 302 16 236 -
25951 1 85 16 236 -
25952 1 91 16 236 -
25956 1 303 16 236 -
25966 1 135 16 236 -
25970 1 114 16 236 -
25974 1 304 16 236 -
25975 1 10 16 236 -
25976 1 9 16 236 -
25977 1 4 16 236 -
25978 1 68 16 236 -
25979 1 220 16 236 -
25980 1 305 16 236 -
25981 1 306 16 236 -
25982 1 1 16 236 -
25984 1 307 16 236 -
25985 1 308 16 236 -
25986 1 309 16 236 -
25987 1 310 16 236 -
25988 1 311 16 236 -
25989 1 312 16 236 -
25990 1 313 16 236 -
25991 1 314 16 236 -
25992 1 315 16 236 -
26006 1 276 18 195 -
26008 1 227 18 195 -
26018 1 246 18 195 -
26019 1 126 18 195 -
26020 1 260 18 195 -
26025 1 277 18 195 -
26027 1 259 18 195 -
26028 1 120 18 195 -
26029 1 267 18 195 -
26030 1 118 18 195 -
26031 1 124 18 195 -
26032 1 160 18 195 -
26033 1 219 18 195 -
26034 1 218 18 195 -
26035 1 209 18 195 -
26036 1 272 18 195 -
26037 1 239 18 195 -
26039 1 224 18 195 -
26043 1 257 18 195 -
26044 1 278 18 195 -
26045 1 270 18 195 -
26047 1 251 18 195 -
26048 1 125 18 195 -
26052 1 129 18 195 -
26054 1 133 18 195 -
26056 1 241 18 195 -
26057 1 153 18 195 -
26058 1 223 18 195 -
26059 1 182 18 195 -
26062 1 231 18 195 -
26063 1 279 18 195 -
26064 1 244 18 195 -
26065 1 232 18 195 -
26066 1 249 18 195 -
26067 1 131 18 195 -
26068 1 253 18 195 -
26069 1 258 18 195 -
26070 1 201 18 195 -
26071 1 238 18 195 -
26072 1 265 18 195 -
26073 1 230 18 195 -
26074 1 240 18 195 -
26075 1 237 18 195 -
26076 1 266 18 195 -
26077 1 269 18 195 -
26078 1 245 18 195 -
26080 1 264 18 195 -
26081 1 121 18 195 -
26083 1 122 18 195 -
26084 1 128 18 195 -
26085 1 130 18 195 -
26086 1 119 18 195 -
26089 1 208 18 195 -
26090 1 228 18 195 -
26096 1 134 18 195 -
26097 1 263 18 195 -
26098 1 262 18 195 -
26100 1 247 18 195 -
26101 1 248 18 195 -
26103 1 222 18 195 -
26111 1 280 18 195 -
26112 1 281 18 195 -
26125 1 273 18 195 -
26129 1 132 18 195 -
26131 1 282 18 195 -
26134 1 283 18 195 -
26139 1 163 18 195 -
26141 1 284 18 195 -
26143 1 285 18 195 -
26147 1 286 18 195 -
26148 1 287 18 195 -
26149 1 288 18 195 -
26163 1 289 18 195 -
26174 1 188 18 238 -
26189 1 290 18 195 -
26190 1 291 18 195 -
26201 1 5 18 195 -
26202 1 7 18 195 -
26203 1 8 18 195 -
26205 1 6 18 195 -
26300 1 210 18 195 -
26301 1 154 18 195 -
26302 1 43 18 195 -
26303 1 107 18 195 -
26305 1 34 18 195 -
26306 1 59 18 195 -
26307 1 97 18 195 -
26308 1 256 18 195 -
26309 1 221 18 195 -
26310 1 235 18 195 -
26311 1 250 18 195 -
26312 1 236 18 195 -
26313 1 65 18 195 -
26314 1 254 18 195 -
26315 1 226 18 195 -
26316 1 123 18 195 -
26317 1 103 18 195 -
26318 1 261 18 195 -
26319 1 42 18 195 -
26320 1 101 18 195 -
26321 1 117 18 195 -
26323 1 67 18 195 -
26324 1 76 18 195 -
26325 1 111 18 195 -
26326 1 46 18 195 -
26327 1 243 18 195 -
26328 1 57 18 195 -
26329 1 79 18 195 -
26330 1 157 18 195 -
26331 1 242 18 195 -
26333 1 225 18 195 -
26334 1 113 18 195 -
26335 1 64 18 195 -
26336 1 109 18 195 -
26337 1 44 18 195 -
26338 1 60 18 195 -
26340 1 51 18 195 -
26341 1 94 18 195 -
26342 1 72 18 195 -
26343 1 75 18 195 -
26344 1 38 18 195 -
26346 1 83 18 195 -
26348 1 41 18 195 -
26349 1 87 18 195 -
26350 1 255 18 195 -
26351 1 53 18 195 -
26352 1 98 18 195 -
26353 1 78 18 195 -
26357 1 268 18 195 -
26358 1 271 18 195 -
26359 1 252 18 195 -
26360 1 212 18 195 -
26361 1 233 18 195 -
26362 1 66 18 195 -
26363 1 82 18 195 -
26364 1 13 18 195 -
26365 1 14 18 195 -
26366 1 15 18 195 -
26367 1 16 18 195 -
26368 1 73 18 195 -
26369 1 18 18 195 -
26370 1 84 18 195 -
26371 1 61 18 195 -
26372 1 102 18 195 -
26373 1 49 18 195 -
26374 1 93 18 195 -
26378 1 19 18 195 -
26379 1 20 18 195 -
26380 1 81 18 195 -
26381 1 17 18 195 -
26382 1 148 18 195 -
26383 1 35 18 195 -
26384 1 36 18 195 -
26385 1 37 18 195 -
26386 1 149 18 195 -
26387 1 45 18 195 -
26388 1 89 18 195 -
26389 1 69 18 195 -
26390 1 74 18 195 -
26391 1 110 18 195 -
26392 1 106 18 195 -
26393 1 54 18 195 -
26394 1 52 18 195 -
26395 1 215 18 195 -
26397 1 2 18 195 -
26398 1 58 18 195 -
26400 1 151 18 195 -
26401 1 21 18 195 -
26402 1 22 18 195 -
26403 1 23 18 195 -
26404 1 24 18 195 -
26405 1 25 18 195 -
26406 1 26 18 195 -
26407 1 27 18 195 -
26408 1 28 18 195 -
26470 1 292 18 195 -
26471 1 185 18 195 -
26472 1 293 18 195 -
26473 1 216 18 195 -
26485 1 88 18 195 -
26488 1 294 18 195 -
26489 1 39 18 195 -
26521 1 189 18 195 -
26529 1 190 18 195 -
26576 1 92 18 195 -
26581 1 164 18 195 -
26582 1 295 18 195 -
26585 1 296 18 195 -
26586 1 297 18 195 -
26588 1 214 18 195 -
26599 1 213 18 195 -
26610 1 298 18 195 -
26611 1 162 18 195 -
26613 1 161 18 195 -
26631 1 299 18 195 -
26635 1 186 18 195 -
26636 1 300 18 195 -
26649 1 217 18 195 -
26765 1 301 18 195 -
26770 1 32 18 195 -
26772 1 275 18 195 -
26804 1 183 18 195 -
26829 1 229 18 195 -
26856 1 274 18 195 -
26868 1 99 18 195 -
26874 1 211 18 195 -
26880 1 11 18 195 -
26884 1 108 18 195 -
26912 1 55 18 195 -
26913 1 302 18 195 -
26951 1 85 18 195 -
26952 1 91 18 195 -
26956 1 303 18 195 -
26966 1 135 18 195 -
26970 1 114 18 195 -
26974 1 304 18 195 -
26975 1 10 18 195 -
26976 1 9 18 195 -
26977 1 4 18 195 -
26978 1 68 18 195 -
26979 1 220 18 195 -
26980 1 305 18 195 -
26981 1 306 18 195 -
26982 1 1 18 195 -
26984 1 307 18 195 -
26985 1 308 18 195 -
26986 1 309 18 195 -
26987 1 310 18 195 -
26988 1 311 18 195 -
26989 1 312 18 195 -
26990 1 313 18 195 -
26991 1 314 18 195 -
26992 1 315 18 195 -
27006 1 276 18 202 -
27008 1 227 18 202 -
27018 1 246 18 202 -
27019 1 126 18 202 -
27020 1 260 18 202 -
27025 1 277 18 202 -
27027 1 259 18 202 -
27028 1 120 18 202 -
27029 1 267 18 202 -
27030 1 118 18 202 -
27031 1 124 18 202 -
27032 1 160 18 202 -
27033 1 219 18 202 -
27034 1 218 18 202 -
27035 1 209 18 202 -
27036 1 272 18 202 -
27037 1 239 18 202 -
27039 1 224 18 202 -
27043 1 257 18 202 -
27044 1 278 18 202 -
27045 1 270 18 202 -
27047 1 251 18 202 -
27048 1 125 18 202 -
27052 1 129 18 202 -
27054 1 133 18 202 -
27056 1 241 18 202 -
27057 1 153 18 202 -
27058 1 223 18 202 -
27059 1 182 18 202 -
27062 1 231 18 202 -
27063 1 279 18 202 -
27064 1 244 18 202 -
27065 1 232 18 202 -
27066 1 249 18 202 -
27067 1 131 18 202 -
27068 1 253 18 202 -
27069 1 258 18 202 -
27070 1 201 18 202 -
27071 1 238 18 202 -
27072 1 265 18 202 -
27073 1 230 18 202 -
27074 1 240 18 202 -
27075 1 237 18 202 -
27076 1 266 18 202 -
27077 1 269 18 202 -
27078 1 245 18 202 -
27080 1 264 18 202 -
27081 1 121 18 202 -
27083 1 122 18 202 -
27084 1 128 18 202 -
27085 1 130 18 202 -
27086 1 119 18 202 -
27089 1 208 18 202 -
27090 1 228 18 202 -
27096 1 134 18 202 -
27097 1 263 18 202 -
27098 1 262 18 202 -
27100 1 247 18 202 -
27101 1 248 18 202 -
27103 1 222 18 202 -
27111 1 280 18 202 -
27112 1 281 18 202 -
27125 1 273 18 202 -
27129 1 132 18 202 -
27131 1 282 18 202 -
27134 1 283 18 202 -
27139 1 163 18 202 -
27141 1 284 18 202 -
27143 1 285 18 202 -
27147 1 286 18 202 -
27148 1 287 18 202 -
27149 1 288 18 202 -
27163 1 289 18 202 -
27174 1 188 18 239 -
27189 1 290 18 202 -
27190 1 291 18 202 -
27201 1 5 18 202 -
27202 1 7 18 202 -
27203 1 8 18 202 -
27205 1 6 18 202 -
27300 1 210 18 202 -
27301 1 154 18 202 -
27302 1 43 18 202 -
27303 1 107 18 202 -
27305 1 34 18 202 -
27306 1 59 18 202 -
27307 1 97 18 202 -
27308 1 256 18 202 -
27309 1 221 18 202 -
27310 1 235 18 202 -
27311 1 250 18 202 -
27312 1 236 18 202 -
27313 1 65 18 202 -
27314 1 254 18 202 -
27315 1 226 18 202 -
27316 1 123 18 202 -
27317 1 103 18 202 -
27318 1 261 18 202 -
27319 1 42 18 202 -
27320 1 101 18 202 -
27321 1 117 18 202 -
27323 1 67 18 202 -
27324 1 76 18 202 -
27325 1 111 18 202 -
27326 1 46 18 202 -
27327 1 243 18 202 -
27328 1 57 18 202 -
27329 1 79 18 202 -
27330 1 157 18 202 -
27331 1 242 18 202 -
27333 1 225 18 202 -
27334 1 113 18 202 -
27335 1 64 18 202 -
27336 1 109 18 202 -
27337 1 44 18 202 -
27338 1 60 18 202 -
27340 1 51 18 202 -
27341 1 94 18 202 -
27342 1 72 18 202 -
27343 1 75 18 202 -
27344 1 38 18 202 -
27346 1 83 18 202 -
27348 1 41 18 202 -
27349 1 87 18 202 -
27350 1 255 18 202 -
27351 1 53 18 202 -
27352 1 98 18 202 -
27353 1 78 18 202 -
27357 1 268 18 202 -
27358 1 271 18 202 -
27359 1 252 18 202 -
27360 1 212 18 202 -
27361 1 233 18 202 -
27362 1 66 18 202 -
27363 1 82 18 202 -
27364 1 13 18 202 -
27365 1 14 18 202 -
27366 1 15 18 202 -
27367 1 16 18 202 -
27368 1 73 18 202 -
27369 1 18 18 202 -
27370 1 84 18 202 -
27371 1 61 18 202 -
27372 1 102 18 202 -
27373 1 49 18 202 -
27374 1 93 18 202 -
27378 1 19 18 202 -
27379 1 20 18 202 -
27380 1 81 18 202 -
27381 1 17 18 202 -
27382 1 148 18 202 -
27383 1 35 18 202 -
27384 1 36 18 202 -
27385 1 37 18 202 -
27386 1 149 18 202 -
27387 1 45 18 202 -
27388 1 89 18 202 -
27389 1 69 18 202 -
27390 1 74 18 202 -
27391 1 110 18 202 -
27392 1 106 18 202 -
27393 1 54 18 202 -
27394 1 52 18 202 -
27395 1 215 18 202 -
27397 1 2 18 202 -
27398 1 58 18 202 -
27400 1 151 18 202 -
27401 1 21 18 202 -
27402 1 22 18 202 -
27403 1 23 18 202 -
27404 1 24 18 202 -
27405 1 25 18 202 -
27406 1 26 18 202 -
27407 1 27 18 202 -
27408 1 28 18 202 -
27470 1 292 18 202 -
27471 1 185 18 202 -
27472 1 293 18 202 -
27473 1 216 18 202 -
27485 1 88 18 202 -
27488 1 294 18 202 -
27489 1 39 18 202 -
27521 1 189 18 202 -
27529 1 190 18 202 -
27576 1 92 18 202 -
27581 1 164 18 202 -
27582 1 295 18 202 -
27585 1 296 18 202 -
27586 1 297 18 202 -
27588 1 214 18 202 -
27599 1 213 18 202 -
27610 1 298 18 202 -
27611 1 162 18 202 -
27613 1 161 18 202 -
27631 1 299 18 202 -
27635 1 186 18 202 -
27636 1 300 18 202 -
27649 1 217 18 202 -
27765 1 301 18 202 -
27770 1 32 18 202 -
27772 1 275 18 202 -
27804 1 183 18 202 -
27829 1 229 18 202 -
27856 1 274 18 202 -
27868 1 99 18 202 -
27874 1 211 18 202 -
27880 1 11 18 202 -
27884 1 108 18 202 -
27912 1 55 18 202 -
27913 1 302 18 202 -
27951 1 85 18 202 -
27952 1 91 18 202 -
27956 1 303 18 202 -
27966 1 135 18 202 -
27970 1 114 18 202 -
27974 1 304 18 202 -
27975 1 10 18 202 -
27976 1 9 18 202 -
27977 1 4 18 202 -
27978 1 68 18 202 -
27979 1 220 18 202 -
27980 1 305 18 202 -
27981 1 306 18 202 -
27982 1 1 18 202 -
27984 1 307 18 202 -
27985 1 308 18 202 -
27986 1 309 18 202 -
27987 1 310 18 202 -
27988 1 311 18 202 -
27989 1 312 18 202 -
27990 1 313 18 202 -
27991 1 314 18 202 -
27992 1 315 18 202 -
28006 1 276 36 200 -
28008 1 227 36 200 -
28018 1 246 36 200 -
28019 1 126 36 200 -
28020 1 260 36 200 -
28025 1 277 36 200 -
28027 1 259 36 200 -
28028 1 120 36 200 -
28029 1 267 36 200 -
28030 1 118 36 200 -
28031 1 124 36 200 -
28032 1 160 36 200 -
28033 1 219 36 200 -
28034 1 218 36 200 -
28035 1 209 36 200 -
28036 1 272 36 200 -
28037 1 239 36 200 -
28039 1 224 36 200 -
28043 1 257 36 200 -
28044 1 278 36 200 -
28045 1 270 36 200 -
28047 1 251 36 200 -
28048 1 125 36 200 -
28052 1 129 36 200 -
28054 1 133 36 200 -
28056 1 241 36 200 -
28057 1 153 36 200 -
28058 1 223 36 200 -
28059 1 182 36 200 -
28062 1 231 36 200 -
28063 1 279 36 200 -
28064 1 244 36 200 -
28065 1 232 36 200 -
28066 1 249 36 200 -
28067 1 131 36 200 -
28068 1 253 36 200 -
28069 1 258 36 200 -
28070 1 201 36 200 -
28071 1 238 36 200 -
28072 1 265 36 200 -
28073 1 230 36 200 -
28074 1 240 36 200 -
28075 1 237 36 200 -
28076 1 266 36 200 -
28077 1 269 36 200 -
28078 1 245 36 200 -
28080 1 264 36 200 -
28081 1 121 36 200 -
28083 1 122 36 200 -
28084 1 128 36 200 -
28085 1 130 36 200 -
28086 1 119 36 200 -
28089 1 208 36 200 -
28090 1 228 36 200 -
28096 1 134 36 200 -
28097 1 263 36 200 -
28098 1 262 36 200 -
28100 1 247 36 200 -
28101 1 248 36 200 -
28103 1 222 36 200 -
28111 1 280 36 200 -
28112 1 281 36 200 -
28125 1 273 36 200 -
28129 1 132 36 200 -
28131 1 282 36 200 -
28134 1 283 36 200 -
28139 1 163 36 200 -
28141 1 284 36 200 -
28143 1 285 36 200 -
28147 1 286 36 200 -
28148 1 287 36 200 -
28149 1 288 36 200 -
28163 1 289 36 200 -
28174 1 188 36 240 -
28189 1 290 36 200 -
28190 1 291 36 200 -
28201 1 5 36 200 -
28202 1 7 36 200 -
28203 1 8 36 200 -
28205 1 6 36 200 -
28300 1 210 36 200 -
28301 1 154 36 200 -
28302 1 43 36 200 -
28303 1 107 36 200 -
28305 1 34 36 200 -
28306 1 59 36 200 -
28307 1 97 36 200 -
28308 1 256 36 200 -
28309 1 221 36 200 -
28310 1 235 36 200 -
28311 1 250 36 200 -
28312 1 236 36 200 -
28313 1 65 36 200 -
28314 1 254 36 200 -
28315 1 226 36 200 -
28316 1 123 36 200 -
28317 1 103 36 200 -
28318 1 261 36 200 -
28319 1 42 36 200 -
28320 1 101 36 200 -
28321 1 117 36 200 -
28323 1 67 36 200 -
28324 1 76 36 200 -
28325 1 111 36 200 -
28326 1 46 36 200 -
28327 1 243 36 200 -
28328 1 57 36 200 -
28329 1 79 36 200 -
28330 1 157 36 200 -
28331 1 242 36 200 -
28333 1 225 36 200 -
28334 1 113 36 200 -
28335 1 64 36 200 -
28336 1 109 36 200 -
28337 1 44 36 200 -
28338 1 60 36 200 -
28340 1 51 36 200 -
28341 1 94 36 200 -
28342 1 72 36 200 -
28343 1 75 36 200 -
28344 1 38 36 200 -
28346 1 83 36 200 -
28348 1 41 36 200 -
28349 1 87 36 200 -
28350 1 255 36 200 -
28351 1 53 36 200 -
28352 1 98 36 200 -
28353 1 78 36 200 -
28357 1 268 36 200 -
28358 1 271 36 200 -
28359 1 252 36 200 -
28360 1 212 36 200 -
28361 1 233 36 200 -
28362 1 66 36 200 -
28363 1 82 36 200 -
28364 1 13 36 200 -
28365 1 14 36 200 -
28366 1 15 36 200 -
28367 1 16 36 200 -
28368 1 73 36 200 -
28369 1 18 36 200 -
28370 1 84 36 200 -
28371 1 61 36 200 -
28372 1 102 36 200 -
28373 1 49 36 200 -
28374 1 93 36 200 -
28378 1 19 36 200 -
28379 1 20 36 200 -
28380 1 81 36 200 -
28381 1 17 36 200 -
28382 1 148 36 200 -
28383 1 35 36 200 -
28384 1 36 36 200 -
28385 1 37 36 200 -
28386 1 149 36 200 -
28387 1 45 36 200 -
28388 1 89 36 200 -
28389 1 69 36 200 -
28390 1 74 36 200 -
28391 1 110 36 200 -
28392 1 106 36 200 -
28393 1 54 36 200 -
28394 1 52 36 200 -
28395 1 215 36 200 -
28397 1 2 36 200 -
28398 1 58 36 200 -
28400 1 151 36 200 -
28401 1 21 36 200 -
28402 1 22 36 200 -
28403 1 23 36 200 -
28404 1 24 36 200 -
28405 1 25 36 200 -
28406 1 26 36 200 -
28407 1 27 36 200 -
28408 1 28 36 200 -
28470 1 292 36 200 -
28471 1 185 36 200 -
28472 1 293 36 200 -
28473 1 216 36 200 -
28485 1 88 36 200 -
28488 1 294 36 200 -
28489 1 39 36 200 -
28521 1 189 36 200 -
28529 1 190 36 200 -
28576 1 92 36 200 -
28581 1 164 36 200 -
28582 1 295 36 200 -
28585 1 296 36 200 -
28586 1 297 36 200 -
28588 1 214 36 200 -
28599 1 213 36 200 -
28610 1 298 36 200 -
28611 1 162 36 200 -
28613 1 161 36 200 -
28631 1 299 36 200 -
28635 1 186 36 200 -
28636 1 300 36 200 -
28649 1 217 36 200 -
28765 1 301 36 200 -
28770 1 32 36 200 -
28772 1 275 36 200 -
28804 1 183 36 200 -
28829 1 229 36 200 -
28856 1 274 36 200 -
28868 1 99 36 200 -
28874 1 211 36 200 -
28880 1 11 36 200 -
28884 1 108 36 200 -
28912 1 55 36 200 -
28913 1 302 36 200 -
28951 1 85 36 200 -
28952 1 91 36 200 -
28956 1 303 36 200 -
28966 1 135 36 200 -
28970 1 114 36 200 -
28974 1 304 36 200 -
28975 1 10 36 200 -
28976 1 9 36 200 -
28977 1 4 36 200 -
28978 1 68 36 200 -
28979 1 220 36 200 -
28980 1 305 36 200 -
28981 1 306 36 200 -
28982 1 1 36 200 -
28984 1 307 36 200 -
28985 1 308 36 200 -
28986 1 309 36 200 -
28987 1 310 36 200 -
28988 1 311 36 200 -
28989 1 312 36 200 -
28990 1 313 36 200 -
28991 1 314 36 200 -
28992 1 315 36 200 -
29174 1 188 36 241 -
32301 1 34 576 242 -
32302 1 34 576 243 -
32303 1 34 576 244 -
32304 1 34 576 245 -
32305 1 34 576 246 -
32306 1 34 576 247 -
32307 1 34 576 248 -
32308 1 34 576 249 -
32309 1 34 576 250 -
32310 1 34 576 251 -
32311 1 34 576 252 -
32312 1 34 576 253 -
32313 1 34 576 254 -
32314 1 34 576 255 -
32315 1 34 576 256 -
32316 1 34 576 257 -
32317 1 34 576 258 -
32318 1 34 576 259 -
32319 1 34 576 260 -
32320 1 34 576 261 -
32321 1 34 576 262 -
32322 1 34 576 263 -
32323 1 34 576 264 -
32324 1 34 576 265 -
32325 1 34 576 266 -
32326 1 34 576 267 -
32327 1 34 576 268 -
32328 1 34 576 269 -
32329 1 34 576 270 -
32330 1 34 576 271 -
32331 1 34 576 272 -
32350 1 34 576 273 -
32351 1 34 576 274 -
32352 1 34 576 275 -
32353 1 34 576 276 -
32354 1 34 576 277 -
32355 1 34 576 278 -
32357 1 34 576 279 -
32358 1 34 576 280 -
32359 1 34 576 281 -
32360 1 34 576 282 -
32361 1 34 576 283 -
32362 1 34 576 284 -
32363 1 34 576 285 -
32364 1 34 576 286 -
32365 1 34 576 287 -
32366 1 34 576 288 -
32367 1 34 576 289 -
32368 1 34 576 290 -
32369 1 34 576 291 -
32370 1 34 576 292 -
32371 1 34 576 293 -
32372 1 34 576 294 -
32373 1 34 576 295 -
32374 1 34 576 296 -
32375 1 34 576 297 -
32376 1 34 576 298 -
32377 1 34 576 299 -
9006 1 276 16 3 -
9008 1 227 16 3 -
9018 1 246 16 3 -
9019 1 126 16 3 -
9020 1 260 16 3 -
9025 1 277 16 3 -
9027 1 259 16 3 -
9028 1 120 16 3 -
9029 1 267 16 3 -
9030 1 118 16 3 -
9031 1 124 16 3 -
9032 1 50 16 3 -
9032 1 160 16 3 -
9033 1 219 16 3 -
9034 1 218 16 3 -
9035 1 234 16 3 -
9035 1 209 16 3 -
9036 1 272 16 3 -
9037 1 239 16 3 -
9039 1 224 16 3 -
9043 1 257 16 3 -
9044 1 278 16 3 -
9045 1 270 16 3 -
9047 1 251 16 3 -
9048 1 125 16 3 -
9052 1 129 16 3 -
9054 1 133 16 3 -
9056 1 241 16 3 -
9057 1 153 16 3 -
9058 1 223 16 3 -
9059 1 182 16 3 -
9062 1 231 16 3 -
9063 1 279 16 3 -
9064 1 244 16 3 -
9065 1 232 16 3 -
9066 1 249 16 3 -
9067 1 131 16 3 -
9068 1 253 16 3 -
9069 1 258 16 3 -
9070 1 201 16 3 -
9071 1 238 16 3 -
9072 1 265 16 3 -
9073 1 230 16 3 -
9074 1 240 16 3 -
9075 1 237 16 3 -
9076 1 266 16 3 -
9077 1 269 16 3 -
9078 1 245 16 3 -
9080 1 264 16 3 -
9081 1 121 16 3 -
9083 1 122 16 3 -
9084 1 128 16 3 -
9085 1 130 16 3 -
9089 1 208 16 3 -
9090 1 228 16 3 -
9096 1 134 16 3 -
9097 1 263 16 3 -
9098 1 262 16 3 -
9100 1 247 16 3 -
9101 1 248 16 3 -
9103 1 222 16 3 -
9111 1 280 16 3 -
9112 1 281 16 3 -
9129 1 132 16 3 -
9131 1 282 16 3 -
9134 1 283 16 3 -
9139 1 163 16 3 -
9141 1 284 16 3 -
9143 1 285 16 3 -
9147 1 286 16 3 -
9148 1 287 16 3 -
9149 1 288 16 3 -
9163 1 289 16 3 -
9189 1 290 16 3 -
9190 1 291 16 3 -
9205 1 6 16 3 -
9300 1 210 16 3 -
9301 1 154 16 3 -
9302 1 43 16 3 -
9303 1 107 16 3 -
9305 1 34 16 3 -
9306 1 59 16 3 -
9307 1 97 16 3 -
9308 1 256 16 3 -
9309 1 221 16 3 -
9310 1 235 16 3 -
9311 1 250 16 3 -
9312 1 236 16 3 -
9313 1 65 16 3 -
9314 1 254 16 3 -
9315 1 226 16 3 -
9316 1 123 16 3 -
9317 1 103 16 3 -
9318 1 261 16 3 -
9319 1 42 16 3 -
9320 1 101 16 3 -
9321 1 117 16 3 -
9323 1 67 16 3 -
9324 1 76 16 3 -
9325 1 111 16 3 -
9326 1 46 16 3 -
9327 1 243 16 3 -
9328 1 57 16 3 -
9329 1 79 16 3 -
9331 1 242 16 3 -
9333 1 225 16 3 -
9334 1 113 16 3 -
9335 1 64 16 3 -
9336 1 109 16 3 -
9337 1 44 16 3 -
9338 1 60 16 3 -
9340 1 51 16 3 -
9341 1 94 16 3 -
9342 1 72 16 3 -
9343 1 75 16 3 -
9344 1 38 16 3 -
9346 1 83 16 3 -
9348 1 41 16 3 -
9349 1 87 16 3 -
9350 1 255 16 3 -
9351 1 53 16 3 -
9352 1 98 16 3 -
9353 1 78 16 3 -
9357 1 268 16 3 -
9358 1 271 16 3 -
9359 1 252 16 3 -
9360 1 212 16 3 -
9361 1 233 16 3 -
9362 1 66 16 3 -
9363 1 82 16 3 -
9364 1 13 16 3 -
9365 1 14 16 3 -
9366 1 15 16 3 -
9367 1 16 16 3 -
9368 1 73 16 3 -
9369 1 18 16 3 -
9370 1 84 16 3 -
9371 1 61 16 3 -
9372 1 102 16 3 -
9373 1 49 16 3 -
9374 1 93 16 3 -
9378 1 19 16 3 -
9379 1 20 16 3 -
9380 1 81 16 3 -
9381 1 17 16 3 -
9382 1 148 16 3 -
9383 1 35 16 3 -
9384 1 36 16 3 -
9385 1 37 16 3 -
9386 1 149 16 3 -
9387 1 45 16 3 -
9388 1 89 16 3 -
9389 1 69 16 3 -
9390 1 74 16 3 -
9391 1 110 16 3 -
9392 1 106 16 3 -
9393 1 54 16 3 -
9394 1 52 16 3 -
9395 1 215 16 3 -
9397 1 2 16 3 -
9398 1 58 16 3 -
9400 1 151 16 3 -
9401 1 21 16 3 -
9402 1 22 16 3 -
9403 1 23 16 3 -
9404 1 24 16 3 -
9405 1 25 16 3 -
9406 1 26 16 3 -
9407 1 27 16 3 -
9408 1 28 16 3 -
9470 1 292 16 3 -
9471 1 185 16 3 -
9472 1 293 16 3 -
9473 1 216 16 3 -
9485 1 88 16 3 -
9488 1 294 16 3 -
9489 1 39 16 3 -
9521 1 189 16 3 -
9529 1 190 16 3 -
9576 1 92 16 3 -
9581 1 164 16 3 -
9582 1 295 16 3 -
9585 1 296 16 3 -
9586 1 297 16 3 -
9588 1 214 16 3 -
9599 1 213 16 3 -
9610 1 298 16 3 -
9611 1 162 16 3 -
9613 1 161 16 3 -
9631 1 299 16 3 -
9635 1 186 16 3 -
9636 1 300 16 3 -
9649 1 217 16 3 -
9765 1 301 16 3 -
9770 1 32 16 3 -
9772 1 275 16 3 -
9804 1 183 16 3 -
9829 1 229 16 3 -
9856 1 274 16 3 -
9868 1 99 16 3 -
9874 1 211 16 3 -
9880 1 11 16 3 -
9884 1 108 16 3 -
9912 1 55 16 3 -
9913 1 302 16 3 -
9951 1 85 16 3 -
9952 1 91 16 3 -
9956 1 303 16 3 -
9966 1 135 16 3 -
9974 1 304 16 3 -
9975 1 10 16 3 -
9976 1 9 16 3 -
9977 1 4 16 3 -
9978 1 68 16 3 -
9979 1 220 16 3 -
9980 1 305 16 3 -
9981 1 306 16 3 -
9982 1 1 16 3 -
9984 1 307 16 3 -
9985 1 308 16 3 -
9986 1 309 16 3 -
9987 1 310 16 3 -
9988 1 311 16 3 -
9989 1 312 16 3 -
9990 1 313 16 3 -
9991 1 314 16 3 -
9992 1 315 16 3 -
@gregtech:gt.metaitem.02
16008 1 227 864 204 -
16019 1 126 864 204 -
16028 1 120 864 204 -
16030 1 118 864 204 -
16031 1 124 864 204 -
16032 1 160 864 204 -
16033 1 219 864 204 -
16034 1 218 864 204 -
16048 1 125 864 204 -
16052 1 129 864 204 -
16054 1 133 864 204 -
16067 1 131 864 204 -
16081 1 121 864 204 -
16083 1 122 864 204 -
16084 1 128 864 204 -
16085 1 130 864 204 -
16086 1 119 864 204 -
16089 1 208 864 204 -
16090 1 228 864 204 -
16096 1 134 864 204 -
16097 1 263 864 204 -
16098 1 262 864 204 -
16100 1 247 864 204 -
16101 1 248 864 204 -
16111 1 280 864 204 -
16112 1 281 864 204 -
16129 1 132 864 204 -
16139 1 163 864 204 -
16141 1 284 864 204 -
16143 1 285 864 204 -
16147 1 286 864 204 -
16148 1 287 864 204 -
16149 1 288 864 204 -
16201 1 5 864 204 -
16202 1 7 864 204 -
16203 1 8 864 204 -
16205 1 6 864 204 -
16300 1 210 864 204 -
16301 1 154 864 204 -
16302 1 43 864 204 -
16303 1 107 864 204 -
16305 1 34 864 204 -
16306 1 59 864 204 -
16307 1 97 864 204 -
16310 1 235 864 204 -
16311 1 250 864 204 -
16312 1 236 864 204 -
16313 1 65 864 204 -
16316 1 123 864 204 -
16317 1 103 864 204 -
16318 1 261 864 204 -
16319 1 42 864 204 -
16320 1 101 864 204 -
16321 1 117 864 204 -
16323 1 67 864 204 -
16324 1 76 864 204 -
16325 1 111 864 204 -
16326 1 46 864 204 -
16327 1 243 864 204 -
16328 1 57 864 204 -
16329 1 79 864 204 -
16330 1 157 864 204 -
16331 1 242 864 204 -
16333 1 225 864 204 -
16334 1 113 864 204 -
16335 1 64 864 204 -
16336 1 109 864 204 -
16337 1 44 864 204 -
16338 1 60 864 204 -
16340 1 51 864 204 -
16341 1 94 864 204 -
16342 1 72 864 204 -
16343 1 75 864 204 -
16344 1 38 864 204 -
16346 1 83 864 204 -
16348 1 41 864 204 -
16349 1 87 864 204 -
16350 1 255 864 204 -
16351 1 53 864 204 -
16352 1 98 864 204 -
16353 1 78 864 204 -
16362 1 66 864 204 -
16363 1 82 864 204 -
16364 1 13 864 204 -
16365 1 14 864 204 -
16366 1 15 864 204 -
16367 1 16 864 204 -
16368 1 73 864 204 -
16369 1 18 864 204 -
16370 1 84 864 204 -
16371 1 61 864 204 -
16372 1 102 864 204 -
16373 1 49 864 204 -
16374 1 93 864 204 -
16378 1 19 864 204 -
16379 1 20 864 204 -
16380 1 81 864 204 -
16381 1 17 864 204 -
16382 1 148 864 204 -
16383 1 35 864 204 -
16384 1 36 864 204 -
16385 1 37 864 204 -
16386 1 149 864 204 -
16387 1 45 864 204 -
16388 1 89 864 204 -
16389 1 69 864 204 -
16390 1 74 864 204 -
16391 1 110 864 204 -
16392 1 106 864 204 -
16393 1 54 864 204 -
16394 1 52 864 204 -
16397 1 2 864 204 -
16398 1 58 864 204 -
16400 1 151 864 204 -
16401 1 21 864 204 -
16402 1 22 864 204 -
16403 1 23 864 204 -
16404 1 24 864 204 -
16405 1 25 864 204 -
16406 1 26 864 204 -
16407 1 27 864 204 -
16408 1 28 864 204 -
16470 1 292 864 204 -
16472 1 293 864 204 -
16485 1 88 864 204 -
16488 1 294 864 204 -
16489 1 39 864 204 -
16521 1 189 864 204 -
16529 1 190 864 204 -
16576 1 92 864 204 -
16581 1 164 864 204 -
16585 1 296 864 204 -
16586 1 297 864 204 -
16588 1 214 864 204 -
16610 1 298 864 204 -
16613 1 161 864 204 -
16770 1 32 864 204 -
16829 1 229 864 204 -
16868 1 99 864 204 -
16884 1 108 864 204 -
16912 1 55 864 204 -
16913 1 302 864 204 -
16951 1 85 864 204 -
16952 1 91 864 204 -
16966 1 135 864 204 -
16970 1 114 864 204 -
16975 1 10 864 204 -
16976 1 9 864 204 -
16977 1 4 864 204 -
16978 1 68 864 204 -
16979 1 220 864 204 -
16982 1 1 864 204 -
16984 1 307 864 204 -
18006 1 276 72 300 -
18008 1 227 72 300 -
18018 1 246 72 300 -
18019 1 126 72 300 -
18020 1 260 72 300 -
18025 1 277 72 300 -
18027 1 259 72 300 -
18028 1 120 72 300 -
18029 1 267 72 300 -
18030 1 118 72 300 -
18031 1 124 72 300 -
18032 1 160 72 300 -
18033 1 219 72 300 -
18034 1 218 72 300 -
18035 1 209 72 300 -
18036 1 272 72 300 -
18037 1 239 72 300 -
18039 1 224 72 300 -
18043 1 257 72 300 -
18044 1 278 72 300 -
18045 1 270 72 300 -
18047 1 251 72 300 -
18048 1 125 72 300 -
18052 1 129 72 300 -
18054 1 133 72 300 -
18056 1 241 72 300 -
18057 1 153 72 300 -
18058 1 223 72 300 -
18059 1 182 72 300 -
18062 1 231 72 300 -
18063 1 279 72 300 -
18064 1 244 72 300 -
18065 1 232 72 300 -
18066 1 249 72 300 -
18067 1 131 72 300 -
18068 1 253 72 300 -
18069 1 258 72 300 -
18070 1 201 72 300 -
18071 1 238 72 300 -
18072 1 265 72 300 -
18073 1 230 72 300 -
18074 1 240 72 300 -
18075 1 237 72 300 -
18076 1 266 72 300 -
18077 1 269 72 300 -
18078 1 245 72 300 -
18080 1 264 72 300 -
18081 1 121 72 300 -
18083 1 122 72 300 -
18084 1 128 72 300 -
18085 1 130 72 300 -
18086 1 119 72 300 -
18089 1 208 72 300 -
18090 1 228 72 300 -
18096 1 134 72 300 -
18097 1 263 72 300 -
18098 1 262 72 300 -
18100 1 247 72 300 -
18101 1 248 72 300 -
18103 1 222 72 300 -
18111 1 280 72 300 -
18112 1 281 72 300 -
18129 1 132 72 300 -
18131 1 282 72 300 -
18134 1 283 72 300 -
18139 1 163 72 300 -
18141 1 284 72 300 -
18143 1 285 72 300 -
18147 1 286 72 300 -
18148 1 287 72 300 -
18149 1 288 72 300 -
18163 1 289 72 300 -
18174 1 188 72 301 -
18189 1 290 72 300 -
18190 1 291 72 300 -
18201 1 5 72 300 -
18202 1 7 72 300 -
18203 1 8 72 300 -
18205 1 6 72 300 -
18300 1 210 72 300 -
18301 1 154 72 300 -
18302 1 43 72 300 -
18303 1 107 72 300 -
18305 1 34 72 300 -
18306 1 59 72 300 -
18307 1 97 72 300 -
18308 1 256 72 300 -
18309 1 221 72 300 -
18310 1 235 72 300 -
18311 1 250 72 300 -
18312 1 236 72 300 -
18313 1 65 72 300 -
18314 1 254 72 300 -
18315 1 226 72 300 -
18316 1 123 72 300 -
18317 1 103 72 300 -
18318 1 261 72 300 -
18319 1 42 72 300 -
18320 1 101 72 300 -
18321 1 117 72 300 -
18323 1 67 72 300 -
18324 1 76 72 300 -
18325 1 111 72 300 -
18326 1 46 72 300 -
18327 1 243 72 300 -
18328 1 57 72 300 -
18329 1 79 72 300 -
18330 1 157 72 300 -
18331 1 242 72 300 -
18333 1 225 72 300 -
18334 1 113 72 300 -
18335 1 64 72 300 -
18336 1 109 72 300 -
18337 1 44 72 300 -
18338 1 60 72 300 -
18340 1 51 72 300 -
18341 1 94 72 300 -
18342 1 72 72 300 -
18343 1 75 72 300 -
18344 1 38 72 300 -
18346 1 83 72 300 -
18348 1 41 72 300 -
18349 1 87 72 300 -
18350 1 255 72 300 -
18351 1 53 72 300 -
18352 1 98 72 300 -
18353 1 78 72 300 -
18357 1 268 72 300 -
18358 1 271 72 300 -
18359 1 252 72 300 -
18360 1 212 72 300 -
18361 1 233 72 300 -
18362 1 66 72 300 -
18363 1 82 72 300 -
18364 1 13 72 300 -
18365 1 14 72 300 -
18366 1 15 72 300 -
18367 1 16 72 300 -
18368 1 73 72 300 -
18369 1 18 72 300 -
18370 1 84 72 300 -
18371 1 61 72 300 -
18372 1 102 72 300 -
18373 1 49 72 300 -
18374 1 93 72 300 -
18378 1 19 72 300 -
18379 1 20 72 300 -
18380 1 81 72 300 -
18381 1 17 72 300 -
18382 1 148 72 300 -
18383 1 35 72 300 -
18384 1 36 72 300 -
18385 1 37 72 300 -
18386 1 149 72 300 -
18387 1 45 72 300 -
18388 1 89 72 300 -
18389 1 69 72 300 -
18390 1 74 72 300 -
18391 1 110 72 300 -
18392 1 106 72 300 -
18393 1 54 72 300 -
18394 1 52 72 300 -
18395 1 215 72 300 -
18397 1 2 72 300 -
18398 1 58 72 300 -
18400 1 151 72 300 -
18401 1 21 72 300 -
18402 1 22 72 300 -
18403 1 23 72 300 -
18404 1 24 72 300 -
18405 1 25 72 300 -
18406 1 26 72 300 -
18407 1 27 72 300 -
18408 1 28 72 300 -
18470 1 292 72 300 -
18471 1 185 72 300 -
18472 1 293 72 300 -
18473 1 216 72 300 -
18485 1 88 72 300 -
18488 1 294 72 300 -
18489 1 39 72 300 -
18521 1 189 72 300 -
18529 1 190 72 300 -
18576 1 92 72 300 -
18581 1 164 72 300 -
18582 1 295 72 300 -
18585 1 296 72 300 -
18586 1 297 72 300 -
18588 1 214 72 300 -
18599 1 213 72 300 -
18610 1 298 72 300 -
18611 1 162 72 300 -
18613 1 161 72 300 -
18631 1 299 72 300 -
18635 1 186 72 300 -
18636 1 300 72 300 -
18649 1 217 72 300 -
18765 1 301 72 300 -
18770 1 32 72 300 -
18772 1 275 72 300 -
18804 1 183 72 300 -
18829 1 229 72 300 -
18856 1 274 72 300 -
18868 1 99 72 300 -
18874 1 211 72 300 -
18880 1 11 72 300 -
18884 1 108 72 300 -
18890 1 159 72 300 -
18912 1 55 72 300 -
18913 1 302 72 300 -
18951 1 85 72 300 -
18952 1 91 72 300 -
18956 1 303 72 300 -
18966 1 135 72 300 -
18970 1 114 72 300 -
18974 1 304 72 300 -
18975 1 10 72 300 -
18976 1 9 72 300 -
18977 1 4 72 300 -
18978 1 68 72 300 -
18979 1 220 72 300 -
18980 1 305 72 300 -
18981 1 306 72 300 -
18982 1 1 72 300 -
18984 1 307 72 300 -
18985 1 308 72 300 -
18986 1 309 72 300 -
18987 1 310 72 300 -
18988 1 311 72 300 -
18989 1 312 72 300 -
18990 1 313 72 300 -
18991 1 314 72 300 -
18992 1 315 72 300 -
20019 1 126 144 198 -
20028 1 120 144 198 -
20030 1 118 144 198 -
20032 1 160 144 198 -
20033 1 219 144 198 -
20034 1 218 144 198 -
20035 1 209 144 198 -
20044 1 278 144 198 -
20052 1 129 144 198 -
20054 1 133 144 198 -
20057 1 153 144 198 -
20067 1 131 144 198 -
20081 1 121 144 198 -
20083 1 122 144 198 -
20084 1 128 144 198 -
20085 1 130 144 198 -
20086 1 119 144 198 -
20089 1 208 144 198 -
20090 1 228 144 198 -
20111 1 280 144 198 -
20112 1 281 144 198 -
20129 1 132 144 198 -
20139 1 163 144 198 -
20141 1 284 144 198 -
20143 1 285 144 198 -
20147 1 286 144 198 -
20148 1 287 144 198 -
20149 1 288 144 198 -
20174 1 188 144 302 -
20189 1 290 144 198 -
20190 1 291 144 198 -
20201 1 5 144 198 -
20202 1 7 144 198 -
20203 1 8 144 198 -
20205 1 6 144 198 -
20300 1 210 144 198 -
20301 1 154 144 198 -
20302 1 43 144 198 -
20303 1 107 144 198 -
20305 1 34 144 198 -
20306 1 59 144 198 -
20313 1 65 144 198 -
20316 1 123 144 198 -
20317 1 103 144 198 -
20318 1 261 144 198 -
20319 1 42 144 198 -
20320 1 101 144 198 -
20321 1 117 144 198 -
20323 1 67 144 198 -
20324 1 76 144 198 -
20325 1 111 144 198 -
20330 1 157 144 198 -
20334 1 113 144 198 -
20335 1 64 144 198 -
20338 1 60 144 198 -
20343 1 75 144 198 -
20344 1 38 144 198 -
20346 1 83 144 198 -
20348 1 41 144 198 -
20349 1 87 144 198 -
20350 1 255 144 198 -
20351 1 53 144 198 -
20352 1 98 144 198 -
20353 1 78 144 198 -
20357 1 268 144 198 -
20362 1 66 144 198 -
20363 1 82 144 198 -
20364 1 13 144 198 -
20365 1 14 144 198 -
20366 1 15 144 198 -
20367 1 16 144 198 -
20368 1 73 144 198 -
20369 1 18 144 198 -
20370 1 84 144 198 -
20371 1 61 144 198 -
20372 1 102 144 198 -
20373 1 49 144 198 -
20374 1 93 144 198 -
20378 1 19 144 198 -
20379 1 20 144 198 -
20380 1 81 144 198 -
20381 1 17 144 198 -
20382 1 148 144 198 -
20383 1 35 144 198 -
20384 1 36 144 198 -
20385 1 37 144 198 -
20386 1 149 144 198 -
20387 1 45 144 198 -
20388 1 89 144 198 -
20389 1 69 144 198 -
20390 1 74 144 198 -
20391 1 110 144 198 -
20392 1 106 144 198 -
20393 1 54 144 198 -
20394 1 52 144 198 -
20397 1 2 144 198 -
20398 1 58 144 198 -
20400 1 151 144 198 -
20401 1 21 144 198 -
20402 1 22 144 198 -
20403 1 23 144 198 -
20404 1 24 144 198 -
20405 1 25 144 198 -
20406 1 26 144 198 -
20407 1 27 144 198 -
20408 1 28 144 198 -
20470 1 292 144 198 -
20471 1 185 144 198 -
20472 1 293 144 198 -
20473 1 216 144 198 -
20485 1 88 144 198 -
20488 1 294 144 198 -
20489 1 39 144 198 -
20521 1 189 144 198 -
20529 1 190 144 198 -
20576 1 92 144 198 -
20581 1 164 144 198 -
20585 1 296 144 198 -
20586 1 297 144 198 -
20588 1 214 144 198 -
20599 1 213 144 198 -
20610 1 298 144 198 -
20613 1 161 144 198 -
20631 1 299 144 198 -
20635 1 186 144 198 -
20636 1 300 144 198 -
20649 1 217 144 198 -
20765 1 301 144 198 -
20770 1 32 144 198 -
20849 1 195 144 198 -
20850 1 196 144 198 -
20868 1 99 144 198 -
20874 1 211 144 198 -
20880 1 11 144 198 -
20884 1 108 144 198 -
20912 1 55 144 198 -
20913 1 302 144 198 -
20952 1 91 144 198 -
20966 1 135 144 198 -
20970 1 114 144 198 -
20975 1 10 144 198 -
20976 1 9 144 198 -
20977 1 4 144 198 -
20978 1 68 144 198 -
20982 1 1 144 198 -
20984 1 307 144 198 -
21019 1 126 612 201 -
21028 1 120 612 201 -
21030 1 118 612 201 -
21032 1 160 612 201 -
21033 1 219 612 201 -
21034 1 218 612 201 -
21035 1 209 612 201 -
21044 1 278 612 201 -
21052 1 129 612 201 -
21054 1 133 612 201 -
21057 1 153 612 201 -
21067 1 131 612 201 -
21081 1 121 612 201 -
21083 1 122 612 201 -
21084 1 128 612 201 -
21085 1 130 612 201 -
21086 1 119 612 201 -
21089 1 208 612 201 -
21090 1 228 612 201 -
21111 1 280 612 201 -
21112 1 281 612 201 -
21129 1 132 612 201 -
21139 1 163 612 201 -
21141 1 284 612 201 -
21143 1 285 612 201 -
21147 1 286 612 201 -
21148 1 287 612 201 -
21149 1 288 612 201 -
21174 1 188 612 303 -
21189 1 290 612 201 -
21190 1 291 612 201 -
21201 1 5 612 201 -
21202 1 7 612 201 -
21203 1 8 612 201 -
21205 1 6 612 201 -
21300 1 210 612 201 -
21301 1 154 612 201 -
21302 1 43 612 201 -
21303 1 107 612 201 -
21305 1 34 612 201 -
21306 1 59 612 201 -
21313 1 65 612 201 -
21316 1 123 612 201 -
21317 1 103 612 201 -
21318 1 261 612 201 -
21319 1 42 612 201 -
21320 1 101 612 201 -
21321 1 117 612 201 -
21323 1 67 612 201 -
21324 1 76 612 201 -
21325 1 111 612 201 -
21330 1 157 612 201 -
21334 1 113 612 201 -
21335 1 64 612 201 -
21338 1 60 612 201 -
21343 1 75 612 201 -
21344 1 38 612 201 -
21346 1 83 612 201 -
21348 1 41 612 201 -
21349 1 87 612 201 -
21350 1 255 612 201 -
21351 1 53 612 201 -
21352 1 98 612 201 -
21353 1 78 612 201 -
21357 1 268 612 201 -
21362 1 66 612 201 -
21363 1 82 612 201 -
21364 1 13 612 201 -
21365 1 14 612 201 -
21366 1 15 612 201 -
21367 1 16 612 201 -
21368 1 73 612 201 -
21369 1 18 612 201 -
21370 1 84 612 201 -
21371 1 61 612 201 -
21372 1 102 612 201 -
21373 1 49 612 201 -
21374 1 93 612 201 -
21378 1 19 612 201 -
21379 1 20 612 201 -
21380 1 81 612 201 -
21381 1 17 612 201 -
21382 1 148 612 201 -
21383 1 35 612 201 -
21384 1 36 612 201 -
21385 1 37 612 201 -
21386 1 149 612 201 -
21387 1 45 612 201 -
21388 1 89 612 201 -
21389 1 69 612 201 -
21390 1 74 612 201 -
21391 1 110 612 201 -
21392 1 106 612 201 -
21393 1 54 612 201 -
21394 1 52 612 201 -
21397 1 2 612 201 -
21398 1 58 612 201 -
21400 1 151 612 201 -
21401 1 21 612 201 -
21402 1 22 612 201 -
21403 1 23 612 201 -
21404 1 24 612 201 -
21405 1 25 612 201 -
21406 1 26 612 201 -
21407 1 27 612 201 -
21408 1 28 612 201 -
21470 1 292 612 201 -
21472 1 293 612 201 -
21473 1 216 612 201 -
21485 1 88 612 201 -
21488 1 294 612 201 -
21489 1 39 612 201 -
21529 1 190 612 201 -
21576 1 92 612 201 -
21581 1 164 612 201 -
21585 1 296 612 201 -
21586 1 297 612 201 -
21588 1 214 612 201 -
21599 1 213 612 201 -
21610 1 298 612 201 -
21613 1 161 612 201 -
21631 1 299 612 201 -
21765 1 301 612 201 -
21770 1 32 612 201 -
21868 1 99 612 201 -
21884 1 108 612 201 -
21912 1 55 612 201 -
21913 1 302 612 201 -
21952 1 91 612 201 -
21966 1 135 612 201 -
21970 1 114 612 201 -
21975 1 10 612 201 -
21976 1 9 612 201 -
21977 1 4 612 201 -
21978 1 68 612 201 -
21982 1 1 612 201 -
21984 1 307 612 201 -
22006 1 276 144 192 -
22008 1 227 144 192 -
22018 1 246 144 192 -
22019 1 126 144 192 -
22020 1 260 144 192 -
22025 1 277 144 192 -
22027 1 259 144 192 -
22028 1 120 144 192 -
22029 1 267 144 192 -
22030 1 118 144 192 -
22031 1 124 144 192 -
22032 1 160 144 192 -
22033 1 219 144 192 -
22034 1 218 144 192 -
22035 1 209 144 192 -
22036 1 272 144 192 -
22037 1 239 144 192 -
22039 1 224 144 192 -
22043 1 257 144 192 -
22044 1 278 144 192 -
22045 1 270 144 192 -
22047 1 251 144 192 -
22048 1 125 144 192 -
22052 1 129 144 192 -
22054 1 133 144 192 -
22056 1 241 144 192 -
22057 1 153 144 192 -
22058 1 223 144 192 -
22059 1 182 144 192 -
22062 1 231 144 192 -
22063 1 279 144 192 -
22064 1 244 144 192 -
22065 1 232 144 192 -
22066 1 249 144 192 -
22067 1 131 144 192 -
22068 1 253 144 192 -
22069 1 258 144 192 -
22070 1 201 144 192 -
22071 1 238 144 192 -
22072 1 265 144 192 -
22073 1 230 144 192 -
22074 1 240 144 192 -
22075 1 237 144 192 -
22076 1 266 144 192 -
22077 1 269 144 192 -
22078 1 245 144 192 -
22080 1 264 144 192 -
22081 1 121 144 192 -
22083 1 122 144 192 -
22084 1 128 144 192 -
22085 1 130 144 192 -
22086 1 119 144 192 -
22089 1 208 144 192 -
22090 1 228 144 192 -
22096 1 134 144 192 -
22097 1 263 144 192 -
22098 1 262 144 192 -
22100 1 247 144 192 -
22101 1 248 144 192 -
22103 1 222 144 192 -
22111 1 280 144 192 -
22112 1 281 144 192 -
22125 1 273 144 192 -
22129 1 132 144 192 -
22131 1 282 144 192 -
22134 1 283 144 192 -
22139 1 163 144 192 -
22141 1 284 144 192 -
22143 1 285 144 192 -
22147 1 286 144 192 -
22148 1 287 144 192 -
22149 1 288 144 192 -
22163 1 289 144 192 -
22174 1 188 144 304 -
22189 1 290 144 192 -
22190 1 291 144 192 -
22201 1 5 144 192 -
22202 1 7 144 192 -
22203 1 8 144 192 -
22205 1 6 144 192 -
22300 1 210 144 192 -
22301 1 154 144 192 -
22302 1 43 144 192 -
22303 1 107 144 192 -
22305 1 34 144 192 -
22306 1 59 144 192 -
22307 1 97 144 192 -
22308 1 256 144 192 -
22309 1 221 144 192 -
22310 1 235 144 192 -
22311 1 250 144 192 -
22312 1 236 144 192 -
22313 1 65 144 192 -
22314 1 254 144 192 -
22315 1 226 144 192 -
22316 1 123 144 192 -
22317 1 103 144 192 -
22318 1 261 144 192 -
22319 1 42 144 192 -
22320 1 101 144 192 -
22321 1 117 144 192 -
22323 1 67 144 192 -
22324 1 76 144 192 -
22325 1 111 144 192 -
22326 1 46 144 192 -
22327 1 243 144 192 -
22328 1 57 144 192 -
22329 1 79 144 192 -
22330 1 157 144 192 -
22331 1 242 144 192 -
22333 1 225 144 192 -
22334 1 113 144 192 -
22335 1 64 144 192 -
22336 1 109 144 192 -
22337 1 44 144 192 -
22338 1 60 144 192 -
22340 1 51 144 192 -
22341 1 94 144 192 -
22342 1 72 144 192 -
22343 1 75 144 192 -
22344 1 38 144 192 -
22346 1 83 144 192 -
22348 1 41 144 192 -
22349 1 87 144 192 -
22350 1 255 144 192 -
22351 1 53 144 192 -
22352 1 98 144 192 -
22353 1 78 144 192 -
22357 1 268 144 192 -
22358 1 271 144 192 -
22359 1 252 144 192 -
22360 1 212 144 192 -
22361 1 233 144 192 -
22362 1 66 144 192 -
22363 1 82 144 192 -
22364 1 13 144 192 -
22365 1 14 144 192 -
22366 1 15 144 192 -
22367 1 16 144 192 -
22368 1 73 144 192 -
22369 1 18 144 192 -
22370 1 84 144 192 -
22371 1 61 144 192 -
22372 1 102 144 192 -
22373 1 49 144 192 -
22374 1 93 144 192 -
22378 1 19 144 192 -
22379 1 20 144 192 -
22380 1 81 144 192 -
22381 1 17 144 192 -
22382 1 148 144 192 -
22383 1 35 144 192 -
22384 1 36 144 192 -
22385 1 37 144 192 -
22386 1 149 144 192 -
22387 1 45 144 192 -
22388 1 89 144 192 -
22389 1 69 144 192 -
22390 1 74 144 192 -
22391 1 110 144 192 -
22392 1 106 144 192 -
22393 1 54 144 192 -
22394 1 52 144 192 -
22395 1 215 144 192 -
22397 1 2 144 192 -
22398 1 58 144 192 -
22400 1 151 144 192 -
22401 1 21 144 192 -
22402 1 22 144 192 -
22403 1 23 144 192 -
22404 1 24 144 192 -
22405 1 25 144 192 -
22406 1 26 144 192 -
22407 1 27 144 192 -
22408 1 28 144 192 -
22470 1 292 144 192 -
22471 1 185 144 192 -
22472 1 293 144 192 -
22473 1 216 144 192 -
22485 1 88 144 192 -
22488 1 294 144 192 -
22489 1 39 144 192 -
22521 1 189 144 192 -
22529 1 190 144 192 -
22576 1 92 144 192 -
22581 1 164 144 192 -
22582 1 295 144 192 -
22585 1 296 144 192 -
22586 1 297 144 192 -
22588 1 214 144 192 -
22599 1 213 144 192 -
22610 1 298 144 192 -
22611 1 162 144 192 -
22613 1 161 144 192 -
22631 1 299 144 192 -
22635 1 186 144 192 -
22636 1 300 144 192 -
22649 1 217 144 192 -
22765 1 301 144 192 -
22770 1 32 144 192 -
22772 1 275 144 192 -
22829 1 229 144 192 -
22856 1 274 144 192 -
22868 1 99 144 192 -
22874 1 211 144 192 -
22880 1 11 144 192 -
22884 1 108 144 192 -
22912 1 55 144 192 -
22913 1 302 144 192 -
22951 1 85 144 192 -
22952 1 91 144 192 -
22956 1 303 144 192 -
22966 1 135 144 192 -
22970 1 114 144 192 -
22974 1 304 144 192 -
22975 1 10 144 192 -
22976 1 9 144 192 -
22977 1 4 144 192 -
22978 1 68 144 192 -
22979 1 220 144 192 -
22980 1 305 144 192 -
22981 1 306 144 192 -
22982 1 1 144 192 -
22984 1 307 144 192 -
22985 1 308 144 192 -
22986 1 309 144 192 -
22987 1 310 144 192 -
22988 1 311 144 192 -
22989 1 312 144 192 -
22990 1 313 144 192 -
22991 1 314 144 192 -
22992 1 315 144 192 -
31019 1 126 576 197 -
31028 1 120 576 197 -
31030 1 118 576 197 -
31032 1 160 576 197 -
31033 1 219 576 197 -
31034 1 218 576 197 -
31035 1 209 576 197 -
31044 1 278 576 197 -
31052 1 129 576 197 -
31054 1 133 576 197 -
31057 1 153 576 197 -
31067 1 131 576 197 -
31081 1 121 576 197 -
31083 1 122 576 197 -
31084 1 128 576 197 -
31085 1 130 576 197 -
31086 1 119 576 197 -
31089 1 208 576 197 -
31090 1 228 576 197 -
31111 1 280 576 197 -
31112 1 281 576 197 -
31129 1 132 576 197 -
31139 1 163 576 197 -
31141 1 284 576 197 -
31143 1 285 576 197 -
31147 1 286 576 197 -
31148 1 287 576 197 -
31149 1 288 576 197 -
31174 1 188 576 305 -
31189 1 290 576 197 -
31190 1 291 576 197 -
31201 1 5 576 197 -
31202 1 7 576 197 -
31203 1 8 576 197 -
31205 1 6 576 197 -
31300 1 210 576 197 -
31301 1 154 576 197 -
31302 1 43 576 197 -
31303 1 107 576 197 -
31305 1 34 576 197 -
31306 1 59 576 197 -
31313 1 65 576 197 -
31316 1 123 576 197 -
31317 1 103 576 197 -
31318 1 261 576 197 -
31319 1 42 576 197 -
31320 1 101 576 197 -
31321 1 117 576 197 -
31323 1 67 576 197 -
31324 1 76 576 197 -
31325 1 111 576 197 -
31330 1 157 576 197 -
31334 1 113 576 197 -
31335 1 64 576 197 -
31338 1 60 576 197 -
31343 1 75 576 197 -
31344 1 38 576 197 -
31346 1 83 576 197 -
31348 1 41 576 197 -
31349 1 87 576 197 -
31350 1 255 576 197 -
31351 1 53 576 197 -
31352 1 98 576 197 -
31353 1 78 576 197 -
31357 1 268 576 197 -
31362 1 66 576 197 -
31363 1 82 576 197 -
31364 1 13 576 197 -
31365 1 14 576 197 -
31366 1 15 576 197 -
31367 1 16 576 197 -
31368 1 73 576 197 -
31369 1 18 576 197 -
31370 1 84 576 197 -
31371 1 61 576 197 -
31372 1 102 576 197 -
31373 1 49 576 197 -
31374 1 93 576 197 -
31378 1 19 576 197 -
31379 1 20 576 197 -
31380 1 81 576 197 -
31381 1 17 576 197 -
31382 1 148 576 197 -
31383 1 35 576 197 -
31384 1 36 576 197 -
31385 1 37 576 197 -
31386 1 149 576 197 -
31387 1 45 576 197 -
31388 1 89 576 197 -
31389 1 69 576 197 -
31390 1 74 576 197 -
31391 1 110 576 197 -
31392 1 106 576 197 -
31393 1 54 576 197 -
31394 1 52 576 197 -
31397 1 2 576 197 -
31398 1 58 576 197 -
31400 1 151 576 197 -
31401 1 21 576 197 -
31402 1 22 576 197 -
31403 1 23 576 197 -
31404 1 24 576 197 -
31405 1 25 576 197 -
31406 1 26 576 197 -
31407 1 27 576 197 -
31408 1 28 576 197 -
31470 1 292 576 197 -
31471 1 185 576 197 -
31472 1 293 576 197 -
31473 1 216 576 197 -
31485 1 88 576 197 -
31488 1 294 576 197 -
31489 1 39 576 197 -
31521 1 189 576 197 -
31529 1 190 576 197 -
31576 1 92 576 197 -
31581 1 164 576 197 -
31585 1 296 576 197 -
31586 1 297 576 197 -
31588 1 214 576 197 -
31599 1 213 576 197 -
31610 1 298 576 197 -
31613 1 161 576 197 -
31631 1 299 576 197 -
31635 1 186 576 197 -
31636 1 300 576 197 -
31649 1 217 576 197 -
31765 1 301 576 197 -
31770 1 32 576 197 -
31849 1 195 576 197 -
31850 1 196 576 197 -
31868 1 99 576 197 -
31874 1 211 576 197 -
31880 1 11 576 197 -
31884 1 108 576 197 -
31912 1 55 576 197 -
31913 1 302 576 197 -
31952 1 91 576 197 -
31966 1 135 576 197 -
31970 1 114 576 197 -
31975 1 10 576 197 -
31976 1 9 576 197 -
31977 1 4 576 197 -
31978 1 68 576 197 -
31982 1 1 576 197 -
31984 1 307 576 197 -
32010 1 320 100 4 -
32414 1 321 72 4 -
32415 1 322 72 4 -
32416 1 323 72 4 -
32417 1 324 72 4 -
32418 1 325 72 4 -
32419 1 326 72 4 -
32420 1 327 72 4 -
32421 1 328 72 4 -
32422 1 329 72 4 -
32423 1 330 72 4 -
32424 1 331 72 4 -
32425 1 332 72 4 -
32426 1 333 72 4 -
32427 1 334 72 4 -
32428 1 335 72 4 -
32429 1 336 72 4 -
32558 1 337 250 306 -
32558 1 338 144 306 -
8008 1 227 576 307 -
8019 1 126 576 307 -
8028 1 120 576 307 -
8030 1 118 576 307 -
8031 1 124 576 307 -
8032 1 160 576 307 -
8033 1 219 576 307 -
8034 1 218 576 307 -
8048 1 125 576 307 -
8052 1 129 576 307 -
8054 1 133 576 307 -
8067 1 131 576 307 -
8081 1 121 576 307 -
8083 1 122 576 307 -
8084 1 128 576 307 -
8085 1 130 576 307 -
8086 1 119 576 307 -
8089 1 208 576 307 -
8090 1 228 576 307 -
8096 1 134 576 307 -
8097 1 263 576 307 -
8098 1 262 576 307 -
8100 1 247 576 307 -
8101 1 248 576 307 -
8111 1 280 576 307 -
8112 1 281 576 307 -
8129 1 132 576 307 -
8139 1 163 576 307 -
8141 1 284 576 307 -
8143 1 285 576 307 -
8147 1 286 576 307 -
8148 1 287 576 307 -
8149 1 288 576 307 -
8201 1 5 576 307 -
8202 1 7 576 307 -
8203 1 8 576 307 -
8205 1 6 576 307 -
8300 1 210 576 307 -
8301 1 154 576 307 -
8302 1 43 576 307 -
8303 1 107 576 307 -
8304 1 50 576 307 -
8305 1 34 576 307 -
8306 1 59 576 307 -
8307 1 97 576 307 -
8310 1 235 576 307 -
8311 1 250 576 307 -
8312 1 236 576 307 -
8313 1 65 576 307 -
8316 1 123 576 307 -
8317 1 103 576 307 -
8318 1 261 576 307 -
8319 1 42 576 307 -
8320 1 101 576 307 -
8321 1 117 576 307 -
8323 1 67 576 307 -
8324 1 76 576 307 -
8325 1 111 576 307 -
8326 1 46 576 307 -
8327 1 243 576 307 -
8328 1 57 576 307 -
8329 1 79 576 307 -
8330 1 157 576 307 -
8331 1 242 576 307 -
8333 1 225 576 307 -
8334 1 113 576 307 -
8335 1 64 576 307 -
8336 1 109 576 307 -
8337 1 44 576 307 -
8338 1 60 576 307 -
8340 1 51 576 307 -
8341 1 94 576 307 -
8342 1 72 576 307 -
8343 1 75 576 307 -
8344 1 38 576 307 -
8346 1 83 576 307 -
8348 1 41 576 307 -
8349 1 87 576 307 -
8350 1 255 576 307 -
8351 1 53 576 307 -
8352 1 98 576 307 -
8353 1 78 576 307 -
8362 1 66 576 307 -
8363 1 82 576 307 -
8364 1 13 576 307 -
8365 1 14 576 307 -
8366 1 15 576 307 -
8367 1 16 576 307 -
8368 1 73 576 307 -
8369 1 18 576 307 -
8370 1 84 576 307 -
8371 1 61 576 307 -
8372 1 102 576 307 -
8373 1 49 576 307 -
8374 1 93 576 307 -
8378 1 19 576 307 -
8379 1 20 576 307 -
8380 1 81 576 307 -
8381 1 17 576 307 -
8382 1 148 576 307 -
8383 1 35 576 307 -
8384 1 36 576 307 -
8385 1 37 576 307 -
8386 1 149 576 307 -
8387 1 45 576 307 -
8388 1 89 576 307 -
8389 1 69 576 307 -
8390 1 74 576 307 -
8391 1 110 576 307 -
8392 1 106 576 307 -
8393 1 54 576 307 -
8394 1 52 576 307 -
8397 1 2 576 307 -
8398 1 58 576 307 -
8400 1 151 576 307 -
8401 1 21 576 307 -
8402 1 22 576 307 -
8403 1 23 576 307 -
8404 1 24 576 307 -
8405 1 25 576 307 -
8406 1 26 576 307 -
8407 1 27 576 307 -
8408 1 28 576 307 -
8470 1 292 576 307 -
8472 1 293 576 307 -
8485 1 88 576 307 -
8488 1 294 576 307 -
8489 1 39 576 307 -
8521 1 189 576 307 -
8529 1 190 576 307 -
8576 1 92 576 307 -
8581 1 164 576 307 -
8585 1 296 576 307 -
8586 1 297 576 307 -
8588 1 214 576 307 -
8610 1 298 576 307 -
8613 1 161 576 307 -
8770 1 32 576 307 -
8829 1 229 576 307 -
8868 1 99 576 307 -
8884 1 108 576 307 -
8912 1 55 576 307 -
8913 1 302 576 307 -
8951 1 85 576 307 -
8952 1 91 576 307 -
8966 1 135 576 307 -
8970 1 114 576 307 -
8975 1 10 576 307 -
8976 1 9 576 307 -
8977 1 4 576 307 -
8978 1 68 576 307 -
8979 1 220 576 307 -
8982 1 1 576 307 -
8984 1 307 576 307 -
@gregtech:gt.metaitem.03
32012 1 339 1000 4 -
32012 1 159 144 4 -
32022 1 162 72 306 -
32022 1 300 36 306 -
32022 1 216 36 306 -
32023 1 184 288 4 -
32192 8 340 144 308 -
32272 1 341 1500 309 -
6174 1 188 9216 310 -
@gtnhlanth:tile.casing.shielded_accelerator_glass
0 1 162 144 311 -
@minecraft:anvil
0 1 50 4464 5 -
0 1 160 4464 5 -
@minecraft:ender_pearl
0 1 147 250 4 -
@minecraft:glass
0 1 159 144 2 -
@minecraft:glass_bottle
0 1 159 144 312 -
@minecraft:glowstone
0 1 317 576 2 -
@minecraft:gold_block
0 1 119 1296 2 -
@minecraft:gold_ingot
0 1 119 144 1 -
@minecraft:gold_nugget
0 1 119 16 3 -
@minecraft:iron_block
0 1 50 1296 2 -
0 1 160 1296 2 -
@minecraft:iron_ingot
0 1 50 144 1 -
0 1 160 144 1 -
@minecraft:obsidian
0 1 342 1000 2 -
0 1 183 288 2 -
@minecraft:redstone_block
0 1 316 1296 2 -
@minecraft:snow
0 1 343 1000 2 -
0 1 344 1000 2 -
@minecraft:snowball
0 1 343 250 4 -
0 1 344 250 4 -
@miscutils:blockBlockAbyssalAlloy
0 1 345 1296 2 -
@miscutils:blockBlockAdvancedNitinol
0 1 346 1296 2 -
@miscutils:blockBlockAncientGranite
0 1 347 1296 2 -
@miscutils:blockBlockArcanite
0 1 348 1296 2 -
@miscutils:blockBlockArceusAlloy2B
0 1 349 1296 2 -
@miscutils:blockBlockAstralTitanium
0 1 350 1296 2 -
@miscutils:blockBlockBabbitAlloy
0 1 351 1296 2 -
@miscutils:blockBlockBlackMetal
0 1 352 1296 2 -
@miscutils:blockBlockBlackTitanium
0 1 353 1296 2 -
@miscutils:blockBlockBloodSteel
0 1 354 1296 2 -
@miscutils:blockBlockBotmium
0 1 355 1296 2 -
@miscutils:blockBlockCelestialTungsten
0 1 356 1296 2 -
@miscutils:blockBlockChromaticGlass
0 1 357 1296 2 -
@miscutils:blockBlockCinobiteA243
0 1 358 1296 2 -
@miscutils:blockBlockCurium
0 1 359 1296 2 -
@miscutils:blockBlockDragonblood
0 1 360 1296 2 -
@miscutils:blockBlockEglinSteel
0 1 361 1296 2 -
@miscutils:blockBlockEnergyCrystal
0 1 362 1296 2 -
@miscutils:blockBlockFermium
0 1 363 1296 2 -
@miscutils:blockBlockGermanium
0 1 364 1296 2 -
@miscutils:blockBlockGrisium
0 1 365 1296 2 -
@miscutils:blockBlockHS188A
0 1 366 1296 2 -
@miscutils:blockBlockHastelloyC276
0 1 367 1296 2 -
@miscutils:blockBlockHastelloyN
0 1 368 1296 2 -
@miscutils:blockBlockHastelloyW
0 1 369 1296 2 -
@miscutils:blockBlockHastelloyX
0 1 207 1296 2 -
@miscutils:blockBlockHeLiCoPtEr
0 1 370 1296 2 -
@miscutils:blockBlockHypogen
0 1 371 1296 2 -
@miscutils:blockBlockIncoloy020
0 1 372 1296 2 -
@miscutils:blockBlockIncoloyDS
0 1 373 1296 2 -
@miscutils:blockBlockIncoloyMA956
0 1 374 1296 2 -
@miscutils:blockBlockInconel625
0 1 375 1296 2 -
@miscutils:blockBlockInconel690
0 1 205 1296 2 -
@miscutils:blockBlockInconel792
0 1 206 1296 2 -
@miscutils:blockBlockIndalloy140
0 1 376 1296 2 -
@miscutils:blockBlockIodine
0 1 377 1296 2 -
@miscutils:blockBlockLafiumCompound
0 1 378 1296 2 -
@miscutils:blockBlockLaurenium
0 1 379 1296 2 -
@miscutils:blockBlockLithium7
0 1 380 1296 2 -
@miscutils:blockBlockMaragingSteel250
0 1 381 1296 2 -
@miscutils:blockBlockMaragingSteel300
0 1 203 1296 2 -
@miscutils:blockBlockMaragingSteel350
0 1 204 1296 2 -
@miscutils:blockBlockNeptunium
0 1 382 1296 2 -
@miscutils:blockBlockNiobiumCarbide
0 1 383 1296 2 -
@miscutils:blockBlockNitinol60
0 1 384 1296 2 -
@miscutils:blockBlockOctiron
0 1 385 1296 2 -
@miscutils:blockBlockPikyonium64B
0 1 386 1296 2 -
@miscutils:blockBlockPlutonium238
0 1 387 1296 2 -
@miscutils:blockBlockPolonium
0 1 388 1296 2 -
@miscutils:blockBlockPotin
0 1 202 1296 2 -
@miscutils:blockBlockProtactinium
0 1 389 1296 2 -
@miscutils:blockBlockQuantum
0 1 390 1296 2 -
@miscutils:blockBlockRadium
0 1 391 1296 2 -
@miscutils:blockBlockRhenium
0 1 392 1296 2 -
@miscutils:blockBlockRhugnor
0 1 194 1296 2 -
@miscutils:blockBlockRunite
0 1 393 1296 2 -
@miscutils:blockBlockSelenium
0 1 394 1296 2 -
@miscutils:blockBlockSiliconCarbide
0 1 395 1296 2 -
@miscutils:blockBlockStaballoy
0 1 198 1296 2 -
@miscutils:blockBlockStellite
0 1 396 1296 2 -
@miscutils:blockBlockTalonite
0 1 397 1296 2 -
@miscutils:blockBlockTantalloy60
0 1 199 1296 2 -
@miscutils:blockBlockTantalloy61
0 1 200 1296 2 -
@miscutils:blockBlockTantalumCarbide
0 1 398 1296 2 -
@miscutils:blockBlockTechnetium
0 1 399 1296 2 -
@miscutils:blockBlockThallium
0 1 400 1296 2 -
@miscutils:blockBlockTitansteel
0 1 401 1296 2 -
@miscutils:blockBlockTriniumNaquadahAlloy
0 1 402 1296 2 -
@miscutils:blockBlockTriniumNaquadahCarbonite
0 1 197 1296 2 -
@miscutils:blockBlockTriniumTitaniumAlloy
0 1 403 1296 2 -
@miscutils:blockBlockTumbaga
0 1 404 1296 2 -
@miscutils:blockBlockTungstenTitaniumCarbide
0 1 405 1296 2 -
@miscutils:blockBlockUranium232
0 1 406 1296 2 -
@miscutils:blockBlockUranium233
0 1 407 1296 2 -
@miscutils:blockBlockWatertightSteel
0 1 408 1296 2 -
@miscutils:blockBlockZeron100
0 1 409 1296 2 -
@miscutils:blockBlockZirconiumCarbide
0 1 410 1296 2 -
@miscutils:gt.Volumetric_Flask_32k
0 2 162 16000 313 -
@miscutils:gt.Volumetric_Flask_8k
0 2 162 4000 314 -
@miscutils:gt.Volumetric_Flask_Infinite
0 1 357 2304 315 -
@miscutils:itemBoltAbyssalAlloy
0 1 345 18 195 -
@miscutils:itemBoltArcanite
0 1 348 18 195 -
@miscutils:itemBoltArceusAlloy2B
0 1 349 18 195 -
@miscutils:itemBoltAstralTitanium
0 1 350 18 195 -
@miscutils:itemBoltBlackMetal
0 1 352 18 195 -
@miscutils:itemBoltBloodSteel
0 1 354 18 195 -
@miscutils:itemBoltBotmium
0 1 355 18 195 -
@miscutils:itemBoltCelestialTungsten
0 1 356 18 195 -
@miscutils:itemBoltChromaticGlass
0 1 357 18 195 -
@miscutils:itemBoltCinobiteA243
0 1 358 18 195 -
@miscutils:itemBoltDragonblood
0 1 360 18 195 -
@miscutils:itemBoltEglinSteel
0 1 361 18 195 -
@miscutils:itemBoltEnergyCrystal
0 1 362 18 195 -
@miscutils:itemBoltGermanium
0 1 364 18 195 -
@miscutils:itemBoltGrisium
0 1 365 18 195 -
@miscutils:itemBoltHS188A
0 1 366 18 195 -
@miscutils:itemBoltHastelloyC276
0 1 367 18 195 -
@miscutils:itemBoltHastelloyN
0 1 368 18 195 -
@miscutils:itemBoltHastelloyW
0 1 369 18 195 -
@miscutils:itemBoltHastelloyX
0 1 207 18 195 -
@miscutils:itemBoltHeLiCoPtEr
0 1 370 18 195 -
@miscutils:itemBoltHypogen
0 1 371 18 195 -
@miscutils:itemBoltIncoloy020
0 1 372 18 195 -
@miscutils:itemBoltIncoloyDS
0 1 373 18 195 -
@miscutils:itemBoltIncoloyMA956
0 1 374 18 195 -
@miscutils:itemBoltInconel625
0 1 375 18 195 -
@miscutils:itemBoltInconel690
0 1 205 18 195 -
@miscutils:itemBoltInconel792
0 1 206 18 195 -
@miscutils:itemBoltIodine
0 1 377 18 195 -
@miscutils:itemBoltLafiumCompound
0 1 378 18 195 -
@miscutils:itemBoltLaurenium
0 1 379 18 195 -
@miscutils:itemBoltMaragingSteel250
0 1 381 18 195 -
@miscutils:itemBoltMaragingSteel300
0 1 203 18 195 -
@miscutils:itemBoltMaragingSteel350
0 1 204 18 195 -
@miscutils:itemBoltNiobiumCarbide
0 1 383 18 195 -
@miscutils:itemBoltNitinol60
0 1 384 18 195 -
@miscutils:itemBoltOctiron
0 1 385 18 195 -
@miscutils:itemBoltPikyonium64B
0 1 386 18 195 -
@miscutils:itemBoltPotin
0 1 202 18 195 -
@miscutils:itemBoltQuantum
0 1 390 18 195 -
@miscutils:itemBoltRhenium
0 1 392 18 195 -
@miscutils:itemBoltRhugnor
0 1 194 18 195 -
@miscutils:itemBoltSelenium
0 1 394 18 195 -
@miscutils:itemBoltSiliconCarbide
0 1 395 18 195 -
@miscutils:itemBoltStaballoy
0 1 198 18 195 -
@miscutils:itemBoltStellite
0 1 396 18 195 -
@miscutils:itemBoltTalonite
0 1 397 18 195 -
@miscutils:itemBoltTantalloy60
0 1 199 18 195 -
@miscutils:itemBoltTantalloy61
0 1 200 18 195 -
@miscutils:itemBoltTantalumCarbide
0 1 398 18 195 -
@miscutils:itemBoltThallium
0 1 400 18 195 -
@miscutils:itemBoltTitansteel
0 1 401 18 195 -
@miscutils:itemBoltTriniumNaquadahCarbonite
0 1 197 18 195 -
@miscutils:itemBoltTriniumTitaniumAlloy
0 1 403 18 195 -
@miscutils:itemBoltTumbaga
0 1 404 18 195 -
@miscutils:itemBoltTungstenTitaniumCarbide
0 1 405 18 195 -
@miscutils:itemBoltWatertightSteel
0 1 408 18 195 -
@miscutils:itemBoltZeron100
0 1 409 18 195 -
@miscutils:itemBoltZirconiumCarbide
0 1 410 18 195 -
@miscutils:itemGearAbyssalAlloy
0 1 345 576 197 -
@miscutils:itemGearArcanite
0 1 348 576 197 -
@miscutils:itemGearArceusAlloy2B
0 1 349 576 197 -
@miscutils:itemGearAstralTitanium
0 1 350 576 197 -
@miscutils:itemGearBlackMetal
0 1 352 576 197 -
@miscutils:itemGearBloodSteel
0 1 354 576 197 -
@miscutils:itemGearBotmium
0 1 355 576 197 -
@miscutils:itemGearCelestialTungsten
0 1 356 576 197 -
@miscutils:itemGearChromaticGlass
0 1 357 576 197 -
@miscutils:itemGearCinobiteA243
0 1 358 576 197 -
@miscutils:itemGearDragonblood
0 1 360 576 197 -
@miscutils:itemGearEglinSteel
0 1 361 576 197 -
@miscutils:itemGearEnergyCrystal
0 1 362 576 197 -
@miscutils:itemGearGermanium
0 1 364 576 197 -
@miscutils:itemGearGrisium
0 1 365 576 197 -
@miscutils:itemGearHS188A
0 1 366 576 197 -
@miscutils:itemGearHastelloyC276
0 1 367 576 197 -
@miscutils:itemGearHastelloyN
0 1 368 576 197 -
@miscutils:itemGearHastelloyW
0 1 369 576 197 -
@miscutils:itemGearHastelloyX
0 1 207 576 197 -
@miscutils:itemGearHeLiCoPtEr
0 1 370 576 197 -
@miscutils:itemGearHypogen
0 1 371 576 197 -
@miscutils:itemGearIncoloy020
0 1 372 576 197 -
@miscutils:itemGearIncoloyDS
0 1 373 576 197 -
@miscutils:itemGearIncoloyMA956
0 1 374 576 197 -
@miscutils:itemGearInconel625
0 1 375 576 197 -
@miscutils:itemGearInconel690
0 1 205 576 197 -
@miscutils:itemGearInconel792
0 1 206 576 197 -
@miscutils:itemGearIodine
0 1 377 576 197 -
@miscutils:itemGearLafiumCompound
0 1 378 576 197 -
@miscutils:itemGearLaurenium
0 1 379 576 197 -
@miscutils:itemGearMaragingSteel250
0 1 381 576 197 -
@miscutils:itemGearMaragingSteel300
0 1 203 576 197 -
@miscutils:itemGearMaragingSteel350
0 1 204 576 197 -
@miscutils:itemGearNiobiumCarbide
0 1 383 576 197 -
@miscutils:itemGearNitinol60
0 1 384 576 197 -
@miscutils:itemGearOctiron
0 1 385 576 197 -
@miscutils:itemGearPikyonium64B
0 1 386 576 197 -
@miscutils:itemGearPotin
0 1 202 576 197 -
@miscutils:itemGearQuantum
0 1 390 576 197 -
@miscutils:itemGearRhenium
0 1 392 576 197 -
@miscutils:itemGearRhugnor
0 1 194 576 197 -
@miscutils:itemGearSelenium
0 1 394 576 197 -
@miscutils:itemGearSiliconCarbide
0 1 395 576 197 -
@miscutils:itemGearStaballoy
0 1 198 576 197 -
@miscutils:itemGearStellite
0 1 396 576 197 -
@miscutils:itemGearTalonite
0 1 397 576 197 -
@miscutils:itemGearTantalloy60
0 1 199 576 197 -
@miscutils:itemGearTantalloy61
0 1 200 576 197 -
@miscutils:itemGearTantalumCarbide
0 1 398 576 197 -
@miscutils:itemGearThallium
0 1 400 576 197 -
@miscutils:itemGearTitansteel
0 1 401 576 197 -
@miscutils:itemGearTriniumNaquadahCarbonite
0 1 197 576 197 -
@miscutils:itemGearTriniumTitaniumAlloy
0 1 403 576 197 -
@miscutils:itemGearTumbaga
0 1 404 576 197 -
@miscutils:itemGearTungstenTitaniumCarbide
0 1 405 576 197 -
@miscutils:itemGearWatertightSteel
0 1 408 576 197 -
@miscutils:itemGearZeron100
0 1 409 576 197 -
@miscutils:itemGearZirconiumCarbide
0 1 410 576 197 -
@miscutils:itemIngotAbyssalAlloy
0 1 345 144 1 -
@miscutils:itemIngotAdvancedNitinol
0 1 346 144 1 -
@miscutils:itemIngotAncientGranite
0 1 347 144 1 -
@miscutils:itemIngotArcanite
0 1 348 144 1 -
@miscutils:itemIngotArceusAlloy2B
0 1 349 144 1 -
@miscutils:itemIngotAstralTitanium
0 1 350 144 1 -
@miscutils:itemIngotBabbitAlloy
0 1 351 144 1 -
@miscutils:itemIngotBlackMetal
0 1 352 144 1 -
@miscutils:itemIngotBlackTitanium
0 1 353 144 1 -
@miscutils:itemIngotBloodSteel
0 1 354 144 1 -
@miscutils:itemIngotBotmium
0 1 355 144 1 -
@miscutils:itemIngotCelestialTungsten
0 1 356 144 1 -
@miscutils:itemIngotChromaticGlass
0 1 357 144 1 -
@miscutils:itemIngotCinobiteA243
0 1 358 144 1 -
@miscutils:itemIngotCurium
0 1 359 144 1 -
@miscutils:itemIngotDragonblood
0 1 360 144 1 -
@miscutils:itemIngotEglinSteel
0 1 361 144 1 -
@miscutils:itemIngotEnergyCrystal
0 1 362 144 1 -
@miscutils:itemIngotFermium
0 1 363 144 1 -
@miscutils:itemIngotGermanium
0 1 364 144 1 -
@miscutils:itemIngotGrisium
0 1 365 144 1 -
@miscutils:itemIngotHG1223
0 1 411 144 1 -
@miscutils:itemIngotHS188A
0 1 366 144 1 -
@miscutils:itemIngotHastelloyC276
0 1 367 144 1 -
@miscutils:itemIngotHastelloyN
0 1 368 144 1 -
@miscutils:itemIngotHastelloyW
0 1 369 144 1 -
@miscutils:itemIngotHastelloyX
0 1 207 144 1 -
@miscutils:itemIngotHeLiCoPtEr
0 1 370 144 1 -
@miscutils:itemIngotHypogen
0 1 371 144 1 -
@miscutils:itemIngotIncoloy020
0 1 372 144 1 -
@miscutils:itemIngotIncoloyDS
0 1 373 144 1 -
@miscutils:itemIngotIncoloyMA956
0 1 374 144 1 -
@miscutils:itemIngotInconel625
0 1 375 144 1 -
@miscutils:itemIngotInconel690
0 1 205 144 1 -
@miscutils:itemIngotInconel792
0 1 206 144 1 -
@miscutils:itemIngotIndalloy140
0 1 376 144 1 -
@miscutils:itemIngotIodine
0 1 377 144 1 -
@miscutils:itemIngotLafiumCompound
0 1 378 144 1 -
@miscutils:itemIngotLaurenium
0 1 379 144 1 -
@miscutils:itemIngotLithium7
0 1 380 144 1 -
@miscutils:itemIngotMaragingSteel250
0 1 381 144 1 -
@miscutils:itemIngotMaragingSteel300
0 1 203 144 1 -
@miscutils:itemIngotMaragingSteel350
0 1 204 144 1 -
@miscutils:itemIngotNeptunium
0 1 382 144 1 -
@miscutils:itemIngotNiobiumCarbide
0 1 383 144 1 -
@miscutils:itemIngotNitinol60
0 1 384 144 1 -
@miscutils:itemIngotOctiron
0 1 385 144 1 -
@miscutils:itemIngotPikyonium64B
0 1 386 144 1 -
@miscutils:itemIngotPlutonium238
0 1 387 144 1 -
@miscutils:itemIngotPolonium
0 1 388 144 1 -
@miscutils:itemIngotPotin
0 1 202 144 1 -
@miscutils:itemIngotProtactinium
0 1 389 144 1 -
@miscutils:itemIngotQuantum
0 1 390 144 1 -
@miscutils:itemIngotRadium
0 1 391 144 1 -
@miscutils:itemIngotRhenium
0 1 392 144 1 -
@miscutils:itemIngotRhugnor
0 1 194 144 1 -
@miscutils:itemIngotRunite
0 1 393 144 1 -
@miscutils:itemIngotSelenium
0 1 394 144 1 -
@miscutils:itemIngotSiliconCarbide
0 1 395 144 1 -
@miscutils:itemIngotStaballoy
0 1 198 144 1 -
@miscutils:itemIngotStellite
0 1 396 144 1 -
@miscutils:itemIngotTalonite
0 1 397 144 1 -
@miscutils:itemIngotTantalloy60
0 1 199 144 1 -
@miscutils:itemIngotTantalloy61
0 1 200 144 1 -
@miscutils:itemIngotTantalumCarbide
0 1 398 144 1 -
@miscutils:itemIngotTechnetium
0 1 399 144 1 -
@miscutils:itemIngotThallium
0 1 400 144 1 -
@miscutils:itemIngotTitansteel
0 1 401 144 1 -
@miscutils:itemIngotTriniumNaquadahAlloy
0 1 402 144 1 -
@miscutils:itemIngotTriniumNaquadahCarbonite
0 1 197 144 1 -
@miscutils:itemIngotTriniumTitaniumAlloy
0 1 403 144 1 -
@miscutils:itemIngotTumbaga
0 1 404 144 1 -
@miscutils:itemIngotTungstenTitaniumCarbide
0 1 405 144 1 -
@miscutils:itemIngotUranium232
0 1 406 144 1 -
@miscutils:itemIngotUranium233
0 1 407 144 1 -
@miscutils:itemIngotWatertightSteel
0 1 408 144 1 -
@miscutils:itemIngotZeron100
0 1 409 144 1 -
@miscutils:itemIngotZirconiumCarbide
0 1 410 144 1 -
@miscutils:itemNuggetAbyssalAlloy
0 1 345 16 3 -
@miscutils:itemNuggetAdvancedNitinol
0 1 346 16 3 -
@miscutils:itemNuggetAncientGranite
0 1 347 16 3 -
@miscutils:itemNuggetArcanite
0 1 348 16 3 -
@miscutils:itemNuggetArceusAlloy2B
0 1 349 16 3 -
@miscutils:itemNuggetAstralTitanium
0 1 350 16 3 -
@miscutils:itemNuggetBabbitAlloy
0 1 351 16 3 -
@miscutils:itemNuggetBlackMetal
0 1 352 16 3 -
@miscutils:itemNuggetBlackTitanium
0 1 353 16 3 -
@miscutils:itemNuggetBloodSteel
0 1 354 16 3 -
@miscutils:itemNuggetBotmium
0 1 355 16 3 -
@miscutils:itemNuggetCelestialTungsten
0 1 356 16 3 -
@miscutils:itemNuggetChromaticGlass
0 1 357 16 3 -
@miscutils:itemNuggetCinobiteA243
0 1 358 16 3 -
@miscutils:itemNuggetCurium
0 1 359 16 3 -
@miscutils:itemNuggetDragonblood
0 1 360 16 3 -
@miscutils:itemNuggetEglinSteel
0 1 361 16 3 -
@miscutils:itemNuggetEnergyCrystal
0 1 362 16 3 -
@miscutils:itemNuggetFermium
0 1 363 16 3 -
@miscutils:itemNuggetGermanium
0 1 364 16 3 -
@miscutils:itemNuggetGrisium
0 1 365 16 3 -
@miscutils:itemNuggetHG1223
0 1 411 16 3 -
@miscutils:itemNuggetHS188A
0 1 366 16 3 -
@miscutils:itemNuggetHastelloyC276
0 1 367 16 3 -
@miscutils:itemNuggetHastelloyN
0 1 368 16 3 -
@miscutils:itemNuggetHastelloyW
0 1 369 16 3 -
@miscutils:itemNuggetHastelloyX
0 1 207 16 3 -
@miscutils:itemNuggetHeLiCoPtEr
0 1 370 16 3 -
@miscutils:itemNuggetHypogen
0 1 371 16 3 -
@miscutils:itemNuggetIncoloy020
0 1 372 16 3 -
@miscutils:itemNuggetIncoloyDS
0 1 373 16 3 -
@miscutils:itemNuggetIncoloyMA956
0 1 374 16 3 -
@miscutils:itemNuggetInconel625
0 1 375 16 3 -
@miscutils:itemNuggetInconel690
0 1 205 16 3 -
@miscutils:itemNuggetInconel792
0 1 206 16 3 -
@miscutils:itemNuggetIndalloy140
0 1 376 16 3 -
@miscutils:itemNuggetIodine
0 1 377 16 3 -
@miscutils:itemNuggetLafiumCompound
0 1 378 16 3 -
@miscutils:itemNuggetLaurenium
0 1 379 16 3 -
@miscutils:itemNuggetLithium7
0 1 380 16 3 -
@miscutils:itemNuggetMaragingSteel250
0 1 381 16 3 -
@miscutils:itemNuggetMaragingSteel300
0 1 203 16 3 -
@miscutils:itemNuggetMaragingSteel350
0 1 204 16 3 -
@miscutils:itemNuggetNeptunium
0 1 382 16 3 -
@miscutils:itemNuggetNiobiumCarbide
0 1 383 16 3 -
@miscutils:itemNuggetNitinol60
0 1 384 16 3 -
@miscutils:itemNuggetOctiron
0 1 385 16 3 -
@miscutils:itemNuggetPikyonium64B
0 1 386 16 3 -
@miscutils:itemNuggetPlutonium238
0 1 387 16 3 -
@miscutils:itemNuggetPolonium
0 1 388 16 3 -
@miscutils:itemNuggetPotin
0 1 202 16 3 -
@miscutils:itemNuggetProtactinium
0 1 389 16 3 -
@miscutils:itemNuggetQuantum
0 1 390 16 3 -
@miscutils:itemNuggetRadium
0 1 391 16 3 -
@miscutils:itemNuggetRhenium
0 1 392 16 3 -
@miscutils:itemNuggetRhugnor
0 1 194 16 3 -
@miscutils:itemNuggetRunite
0 1 393 16 3 -
@miscutils:itemNuggetSelenium
0 1 394 16 3 -
@miscutils:itemNuggetSiliconCarbide
0 1 395 16 3 -
@miscutils:itemNuggetStaballoy
0 1 198 16 3 -
@miscutils:itemNuggetStellite
0 1 396 16 3 -
@miscutils:itemNuggetTalonite
0 1 397 16 3 -
@miscutils:itemNuggetTantalloy60
0 1 199 16 3 -
@miscutils:itemNuggetTantalloy61
0 1 200 16 3 -
@miscutils:itemNuggetTantalumCarbide
0 1 398 16 3 -
@miscutils:itemNuggetTechnetium
0 1 399 16 3 -
@miscutils:itemNuggetThallium
0 1 400 16 3 -
@miscutils:itemNuggetTitansteel
0 1 401 16 3 -
@miscutils:itemNuggetTriniumNaquadahAlloy
0 1 402 16 3 -
@miscutils:itemNuggetTriniumNaquadahCarbonite
0 1 197 16 3 -
@miscutils:itemNuggetTriniumTitaniumAlloy
0 1 403 16 3 -
@miscutils:itemNuggetTumbaga
0 1 404 16 3 -
@miscutils:itemNuggetTungstenTitaniumCarbide
0 1 405 16 3 -
@miscutils:itemNuggetUranium232
0 1 406 16 3 -
@miscutils:itemNuggetUranium233
0 1 407 16 3 -
@miscutils:itemNuggetWatertightSteel
0 1 408 16 3 -
@miscutils:itemNuggetZeron100
0 1 409 16 3 -
@miscutils:itemNuggetZirconiumCarbide
0 1 410 16 3 -
@miscutils:itemPlateAbyssalAlloy
0 1 345 144 199 -
@miscutils:itemPlateAdvancedNitinol
0 1 346 144 199 -
@miscutils:itemPlateAncientGranite
0 1 347 144 199 -
@miscutils:itemPlateArcanite
0 1 348 144 199 -
@miscutils:itemPlateArceusAlloy2B
0 1 349 144 199 -
@miscutils:itemPlateAstralTitanium
0 1 350 144 199 -
@miscutils:itemPlateBabbitAlloy
0 1 351 144 199 -
@miscutils:itemPlateBlackMetal
0 1 352 144 199 -
@miscutils:itemPlateBlackTitanium
0 1 353 144 199 -
@miscutils:itemPlateBloodSteel
0 1 354 144 199 -
@miscutils:itemPlateBotmium
0 1 355 144 199 -
@miscutils:itemPlateCelestialTungsten
0 1 356 144 199 -
@miscutils:itemPlateChromaticGlass
0 1 357 144 199 -
@miscutils:itemPlateCinobiteA243
0 1 358 144 199 -
@miscutils:itemPlateDragonblood
0 1 360 144 199 -
@miscutils:itemPlateEglinSteel
0 1 361 144 199 -
@miscutils:itemPlateEnergyCrystal
0 1 362 144 199 -
@miscutils:itemPlateGermanium
0 1 364 144 199 -
@miscutils:itemPlateGrisium
0 1 365 144 199 -
@miscutils:itemPlateHG1223
0 1 411 144 199 -
@miscutils:itemPlateHS188A
0 1 366 144 199 -
@miscutils:itemPlateHastelloyC276
0 1 367 144 199 -
@miscutils:itemPlateHastelloyN
0 1 368 144 199 -
@miscutils:itemPlateHastelloyW
0 1 369 144 199 -
@miscutils:itemPlateHastelloyX
0 1 207 144 199 -
@miscutils:itemPlateHeLiCoPtEr
0 1 370 144 199 -
@miscutils:itemPlateHypogen
0 1 371 144 199 -
@miscutils:itemPlateIncoloy020
0 1 372 144 199 -
@miscutils:itemPlateIncoloyDS
0 1 373 144 199 -
@miscutils:itemPlateIncoloyMA956
0 1 374 144 199 -
@miscutils:itemPlateInconel625
0 1 375 144 199 -
@miscutils:itemPlateInconel690
0 1 205 144 199 -
@miscutils:itemPlateInconel792
0 1 206 144 199 -
@miscutils:itemPlateIndalloy140
0 1 376 144 199 -
@miscutils:itemPlateIodine
0 1 377 144 199 -
@miscutils:itemPlateLafiumCompound
0 1 378 144 199 -
@miscutils:itemPlateLaurenium
0 1 379 144 199 -
@miscutils:itemPlateLithium7
0 1 380 144 199 -
@miscutils:itemPlateMaragingSteel250
0 1 381 144 199 -
@miscutils:itemPlateMaragingSteel300
0 1 203 144 199 -
@miscutils:itemPlateMaragingSteel350
0 1 204 144 199 -
@miscutils:itemPlateNiobiumCarbide
0 1 383 144 199 -
@miscutils:itemPlateNitinol60
0 1 384 144 199 -
@miscutils:itemPlateOctiron
0 1 385 144 199 -
@miscutils:itemPlatePikyonium64B
0 1 386 144 199 -
@miscutils:itemPlatePotin
0 1 202 144 199 -
@miscutils:itemPlateQuantum
0 1 390 144 199 -
@miscutils:itemPlateRhenium
0 1 392 144 199 -
@miscutils:itemPlateRhugnor
0 1 194 144 199 -
@miscutils:itemPlateRunite
0 1 393 144 199 -
@miscutils:itemPlateSelenium
0 1 394 144 199 -
@miscutils:itemPlateSiliconCarbide
0 1 395 144 199 -
@miscutils:itemPlateStaballoy
0 1 198 144 199 -
@miscutils:itemPlateStellite
0 1 396 144 199 -
@miscutils:itemPlateTalonite
0 1 397 144 199 -
@miscutils:itemPlateTantalloy60
0 1 199 144 199 -
@miscutils:itemPlateTantalloy61
0 1 200 144 199 -
@miscutils:itemPlateTantalumCarbide
0 1 398 144 199 -
@miscutils:itemPlateTechnetium
0 1 399 144 199 -
@miscutils:itemPlateThallium
0 1 400 144 199 -
@miscutils:itemPlateTitansteel
0 1 401 144 199 -
@miscutils:itemPlateTriniumNaquadahAlloy
0 1 402 144 199 -
@miscutils:itemPlateTriniumNaquadahCarbonite
0 1 197 144 199 -
@miscutils:itemPlateTriniumTitaniumAlloy
0 1 403 144 199 -
@miscutils:itemPlateTumbaga
0 1 404 144 199 -
@miscutils:itemPlateTungstenTitaniumCarbide
0 1 405 144 199 -
@miscutils:itemPlateUranium232
0 1 406 144 199 -
@miscutils:itemPlateUranium233
0 1 407 144 199 -
@miscutils:itemPlateWatertightSteel
0 1 408 144 199 -
@miscutils:itemPlateZeron100
0 1 409 144 199 -
@miscutils:itemPlateZirconiumCarbide
0 1 410 144 199 -
@miscutils:itemRingAbyssalAlloy
0 1 345 36 200 -
@miscutils:itemRingArcanite
0 1 348 36 200 -
@miscutils:itemRingArceusAlloy2B
0 1 349 36 200 -
@miscutils:itemRingAstralTitanium
0 1 350 36 200 -
@miscutils:itemRingBlackMetal
0 1 352 36 200 -
@miscutils:itemRingBloodSteel
0 1 354 36 200 -
@miscutils:itemRingBotmium
0 1 355 36 200 -
@miscutils:itemRingCelestialTungsten
0 1 356 36 200 -
@miscutils:itemRingChromaticGlass
0 1 357 36 200 -
@miscutils:itemRingCinobiteA243
0 1 358 36 200 -
@miscutils:itemRingDragonblood
0 1 360 36 200 -
@miscutils:itemRingEglinSteel
0 1 361 36 200 -
@miscutils:itemRingEnergyCrystal
0 1 362 36 200 -
@miscutils:itemRingGermanium
0 1 364 36 200 -
@miscutils:itemRingGrisium
0 1 365 36 200 -
@miscutils:itemRingHS188A
0 1 366 36 200 -
@miscutils:itemRingHastelloyC276
0 1 367 36 200 -
@miscutils:itemRingHastelloyN
0 1 368 36 200 -
@miscutils:itemRingHastelloyW
0 1 369 36 200 -
@miscutils:itemRingHastelloyX
0 1 207 36 200 -
@miscutils:itemRingHeLiCoPtEr
0 1 370 36 200 -
@miscutils:itemRingHypogen
0 1 371 36 200 -
@miscutils:itemRingIncoloy020
0 1 372 36 200 -
@miscutils:itemRingIncoloyDS
0 1 373 36 200 -
@miscutils:itemRingIncoloyMA956
0 1 374 36 200 -
@miscutils:itemRingInconel625
0 1 375 36 200 -
@miscutils:itemRingInconel690
0 1 205 36 200 -
@miscutils:itemRingInconel792
0 1 206 36 200 -
@miscutils:itemRingIodine
0 1 377 36 200 -
@miscutils:itemRingLafiumCompound
0 1 378 36 200 -
@miscutils:itemRingLaurenium
0 1 379 36 200 -
@miscutils:itemRingMaragingSteel250
0 1 381 36 200 -
@miscutils:itemRingMaragingSteel300
0 1 203 36 200 -
@miscutils:itemRingMaragingSteel350
0 1 204 36 200 -
@miscutils:itemRingNiobiumCarbide
0 1 383 36 200 -
@miscutils:itemRingNitinol60
0 1 384 36 200 -
@miscutils:itemRingOctiron
0 1 385 36 200 -
@miscutils:itemRingPikyonium64B
0 1 386 36 200 -
@miscutils:itemRingPotin
0 1 202 36 200 -
@miscutils:itemRingQuantum
0 1 390 36 200 -
@miscutils:itemRingRhenium
0 1 392 36 200 -
@miscutils:itemRingSelenium
0 1 394 36 200 -
@miscutils:itemRingSiliconCarbide
0 1 395 36 200 -
@miscutils:itemRingStaballoy
0 1 198 36 200 -
@miscutils:itemRingStellite
0 1 396 36 200 -
@miscutils:itemRingTalonite
0 1 397 36 200 -
@miscutils:itemRingTantalloy60
0 1 199 36 200 -
@miscutils:itemRingTantalloy61
0 1 200 36 200 -
@miscutils:itemRingTantalumCarbide
0 1 398 36 200 -
@miscutils:itemRingThallium
0 1 400 36 200 -
@miscutils:itemRingTitansteel
0 1 401 36 200 -
@miscutils:itemRingTriniumNaquadahCarbonite
0 1 197 36 200 -
@miscutils:itemRingTriniumTitaniumAlloy
0 1 403 36 200 -
@miscutils:itemRingTumbaga
0 1 404 36 200 -
@miscutils:itemRingTungstenTitaniumCarbide
0 1 405 36 200 -
@miscutils:itemRingWatertightSteel
0 1 408 36 200 -
@miscutils:itemRingZeron100
0 1 409 36 200 -
@miscutils:itemRingZirconiumCarbide
0 1 410 36 200 -
@miscutils:itemRodAbyssalAlloy
0 1 345 72 203 -
@miscutils:itemRodAmmoniumBifluoride
0 1 412 72 203 -
@miscutils:itemRodArcanite
0 1 348 72 203 -
@miscutils:itemRodArceusAlloy2B
0 1 349 72 203 -
@miscutils:itemRodAstralTitanium
0 1 350 72 203 -
@miscutils:itemRodBerylliumFluoride
0 1 413 72 203 -
@miscutils:itemRodBerylliumHydroxide
0 1 414 72 203 -
@miscutils:itemRodBlackMetal
0 1 352 72 203 -
@miscutils:itemRodBloodSteel
0 1 354 72 203 -
@miscutils:itemRodBotmium
0 1 355 72 203 -
@miscutils:itemRodCelestialTungsten
0 1 356 72 203 -
@miscutils:itemRodChromaticGlass
0 1 357 72 203 -
@miscutils:itemRodCinobiteA243
0 1 358 72 203 -
@miscutils:itemRodCurium
0 1 359 72 203 -
@miscutils:itemRodDragonblood
0 1 360 72 203 -
@miscutils:itemRodEglinSteel
0 1 361 72 203 -
@miscutils:itemRodEnergyCrystal
0 1 362 72 203 -
@miscutils:itemRodFermium
0 1 363 72 203 -
@miscutils:itemRodGermanium
0 1 364 72 203 -
@miscutils:itemRodGrisium
0 1 365 72 203 -
@miscutils:itemRodHS188A
0 1 366 72 203 -
@miscutils:itemRodHastelloyC276
0 1 367 72 203 -
@miscutils:itemRodHastelloyN
0 1 368 72 203 -
@miscutils:itemRodHastelloyW
0 1 369 72 203 -
@miscutils:itemRodHastelloyX
0 1 207 72 203 -
@miscutils:itemRodHeLiCoPtEr
0 1 370 72 203 -
@miscutils:itemRodHypogen
0 1 371 72 203 -
@miscutils:itemRodIncoloy020
0 1 372 72 203 -
@miscutils:itemRodIncoloyDS
0 1 373 72 203 -
@miscutils:itemRodIncoloyMA956
0 1 374 72 203 -
@miscutils:itemRodInconel625
0 1 375 72 203 -
@miscutils:itemRodInconel690
0 1 205 72 203 -
@miscutils:itemRodInconel792
0 1 206 72 203 -
@miscutils:itemRodIodine
0 1 377 72 203 -
@miscutils:itemRodLFTRFuel1
0 1 415 72 203 -
@miscutils:itemRodLFTRFuel2
0 1 416 72 203 -
@miscutils:itemRodLFTRFuel3
0 1 417 72 203 -
@miscutils:itemRodLafiumCompound
0 1 378 72 203 -
@miscutils:itemRodLaurenium
0 1 379 72 203 -
@miscutils:itemRodLithiumFluoride
0 1 418 72 203 -
@miscutils:itemRodLongAbyssalAlloy
0 1 345 144 192 -
@miscutils:itemRodLongAmmoniumBifluoride
0 1 412 144 192 -
@miscutils:itemRodLongArcanite
0 1 348 144 192 -
@miscutils:itemRodLongArceusAlloy2B
0 1 349 144 192 -
@miscutils:itemRodLongAstralTitanium
0 1 350 144 192 -
@miscutils:itemRodLongBerylliumFluoride
0 1 413 144 192 -
@miscutils:itemRodLongBerylliumHydroxide
0 1 414 144 192 -
@miscutils:itemRodLongBlackMetal
0 1 352 144 192 -
@miscutils:itemRodLongBloodSteel
0 1 354 144 192 -
@miscutils:itemRodLongBotmium
0 1 355 144 192 -
@miscutils:itemRodLongCelestialTungsten
0 1 356 144 192 -
@miscutils:itemRodLongChromaticGlass
0 1 357 144 192 -
@miscutils:itemRodLongCinobiteA243
0 1 358 144 192 -
@miscutils:itemRodLongCurium
0 1 359 144 192 -
@miscutils:itemRodLongDragonblood
0 1 360 144 192 -
@miscutils:itemRodLongEglinSteel
0 1 361 144 192 -
@miscutils:itemRodLongEnergyCrystal
0 1 362 144 192 -
@miscutils:itemRodLongFermium
0 1 363 144 192 -
@miscutils:itemRodLongGermanium
0 1 364 144 192 -
@miscutils:itemRodLongGrisium
0 1 365 144 192 -
@miscutils:itemRodLongHS188A
0 1 366 144 192 -
@miscutils:itemRodLongHastelloyC276
0 1 367 144 192 -
@miscutils:itemRodLongHastelloyN
0 1 368 144 192 -
@miscutils:itemRodLongHastelloyW
0 1 369 144 192 -
@miscutils:itemRodLongHastelloyX
0 1 207 144 192 -
@miscutils:itemRodLongHeLiCoPtEr
0 1 370 144 192 -
@miscutils:itemRodLongHypogen
0 1 371 144 192 -
@miscutils:itemRodLongIncoloy020
0 1 372 144 192 -
@miscutils:itemRodLongIncoloyDS
0 1 373 144 192 -
@miscutils:itemRodLongIncoloyMA956
0 1 374 144 192 -
@miscutils:itemRodLongInconel625
0 1 375 144 192 -
@miscutils:itemRodLongInconel690
0 1 205 144 192 -
@miscutils:itemRodLongInconel792
0 1 206 144 192 -
@miscutils:itemRodLongIodine
0 1 377 144 192 -
@miscutils:itemRodLongLFTRFuel1
0 1 415 144 192 -
@miscutils:itemRodLongLFTRFuel2
0 1 416 144 192 -
@miscutils:itemRodLongLFTRFuel3
0 1 417 144 192 -
@miscutils:itemRodLongLafiumCompound
0 1 378 144 192 -
@miscutils:itemRodLongLaurenium
0 1 379 144 192 -
@miscutils:itemRodLongLithiumFluoride
0 1 418 144 192 -
@miscutils:itemRodLongMaragingSteel250
0 1 381 144 192 -
@miscutils:itemRodLongMaragingSteel300
0 1 203 144 192 -
@miscutils:itemRodLongMaragingSteel350
0 1 204 144 192 -
@miscutils:itemRodLongNeptunium
0 1 382 144 192 -
@miscutils:itemRodLongNeptuniumHexafluoride
0 1 419 144 192 -
@miscutils:itemRodLongNiobiumCarbide
0 1 383 144 192 -
@miscutils:itemRodLongNitinol60
0 1 384 144 192 -
@miscutils:itemRodLongOctiron
0 1 385 144 192 -
@miscutils:itemRodLongPikyonium64B
0 1 386 144 192 -
@miscutils:itemRodLongPlutonium238
0 1 387 144 192 -
@miscutils:itemRodLongPolonium
0 1 388 144 192 -
@miscutils:itemRodLongPotin
0 1 202 144 192 -
@miscutils:itemRodLongProtactinium
0 1 389 144 192 -
@miscutils:itemRodLongQuantum
0 1 390 144 192 -
@miscutils:itemRodLongRadium
0 1 391 144 192 -
@miscutils:itemRodLongRhenium
0 1 392 144 192 -
@miscutils:itemRodLongSelenium
0 1 394 144 192 -
@miscutils:itemRodLongSeleniumHexafluoride
0 1 420 144 192 -
@miscutils:itemRodLongSiliconCarbide
0 1 395 144 192 -
@miscutils:itemRodLongStaballoy
0 1 198 144 192 -
@miscutils:itemRodLongStellite
0 1 396 144 192 -
@miscutils:itemRodLongTalonite
0 1 397 144 192 -
@miscutils:itemRodLongTantalloy60
0 1 199 144 192 -
@miscutils:itemRodLongTantalloy61
0 1 200 144 192 -
@miscutils:itemRodLongTantalumCarbide
0 1 398 144 192 -
@miscutils:itemRodLongTechnetium
0 1 399 144 192 -
@miscutils:itemRodLongTechnetiumHexafluoride
0 1 421 144 192 -
@miscutils:itemRodLongThallium
0 1 400 144 192 -
@miscutils:itemRodLongThoriumHexafluoride
0 1 422 144 192 -
@miscutils:itemRodLongThoriumTetrafluoride
0 1 423 144 192 -
@miscutils:itemRodLongTitansteel
0 1 401 144 192 -
@miscutils:itemRodLongTriniumNaquadahCarbonite
0 1 197 144 192 -
@miscutils:itemRodLongTriniumTitaniumAlloy
0 1 403 144 192 -
@miscutils:itemRodLongTumbaga
0 1 404 144 192 -
@miscutils:itemRodLongTungstenTitaniumCarbide
0 1 405 144 192 -
@miscutils:itemRodLongUranium232
0 1 406 144 192 -
@miscutils:itemRodLongUranium233
0 1 407 144 192 -
@miscutils:itemRodLongUraniumHexafluoride
0 1 424 144 192 -
@miscutils:itemRodLongUraniumTetrafluoride
0 1 425 144 192 -
@miscutils:itemRodLongWatertightSteel
0 1 408 144 192 -
@miscutils:itemRodLongZeron100
0 1 409 144 192 -
@miscutils:itemRodLongZirconiumCarbide
0 1 410 144 192 -
@miscutils:itemRodLongZirconiumTetrafluoride
0 1 426 144 192 -
@miscutils:itemRodMaragingSteel250
0 1 381 72 203 -
@miscutils:itemRodMaragingSteel300
0 1 203 72 203 -
@miscutils:itemRodMaragingSteel350
0 1 204 72 203 -
@miscutils:itemRodNeptunium
0 1 382 72 203 -
@miscutils:itemRodNeptuniumHexafluoride
0 1 419 72 203 -
@miscutils:itemRodNiobiumCarbide
0 1 383 72 203 -
@miscutils:itemRodNitinol60
0 1 384 72 203 -
@miscutils:itemRodOctiron
0 1 385 72 203 -
@miscutils:itemRodPikyonium64B
0 1 386 72 203 -
@miscutils:itemRodPlutonium238
0 1 387 72 203 -
@miscutils:itemRodPolonium
0 1 388 72 203 -
@miscutils:itemRodPotin
0 1 202 72 203 -
@miscutils:itemRodProtactinium
0 1 389 72 203 -
@miscutils:itemRodQuantum
0 1 390 72 203 -
@miscutils:itemRodRadium
0 1 391 72 203 -
@miscutils:itemRodRhenium
0 1 392 72 203 -
@miscutils:itemRodSelenium
0 1 394 72 203 -
@miscutils:itemRodSeleniumHexafluoride
0 1 420 72 203 -
@miscutils:itemRodSiliconCarbide
0 1 395 72 203 -
@miscutils:itemRodStaballoy
0 1 198 72 203 -
@miscutils:itemRodStellite
0 1 396 72 203 -
@miscutils:itemRodTalonite
0 1 397 72 203 -
@miscutils:itemRodTantalloy60
0 1 199 72 203 -
@miscutils:itemRodTantalloy61
0 1 200 72 203 -
@miscutils:itemRodTantalumCarbide
0 1 398 72 203 -
@miscutils:itemRodTechnetium
0 1 399 72 203 -
@miscutils:itemRodTechnetiumHexafluoride
0 1 421 72 203 -
@miscutils:itemRodThallium
0 1 400 72 203 -
@miscutils:itemRodThoriumHexafluoride
0 1 422 72 203 -
@miscutils:itemRodThoriumTetrafluoride
0 1 423 72 203 -
@miscutils:itemRodTitansteel
0 1 401 72 203 -
@miscutils:itemRodTriniumNaquadahCarbonite
0 1 197 72 203 -
@miscutils:itemRodTriniumTitaniumAlloy
0 1 403 72 203 -
@miscutils:itemRodTumbaga
0 1 404 72 203 -
@miscutils:itemRodTungstenTitaniumCarbide
0 1 405 72 203 -
@miscutils:itemRodUranium232
0 1 406 72 203 -
@miscutils:itemRodUranium233
0 1 407 72 203 -
@miscutils:itemRodUraniumHexafluoride
0 1 424 72 203 -
@miscutils:itemRodUraniumTetrafluoride
0 1 425 72 203 -
@miscutils:itemRodWatertightSteel
0 1 408 72 203 -
@miscutils:itemRodZeron100
0 1 409 72 203 -
@miscutils:itemRodZirconiumCarbide
0 1 410 72 203 -
@miscutils:itemRodZirconiumTetrafluoride
0 1 426 72 203 -
@miscutils:itemRotorAbyssalAlloy
0 1 345 612 201 -
@miscutils:itemRotorArcanite
0 1 348 612 201 -
@miscutils:itemRotorArceusAlloy2B
0 1 349 612 201 -
@miscutils:itemRotorAstralTitanium
0 1 350 612 201 -
@miscutils:itemRotorBlackMetal
0 1 352 612 201 -
@miscutils:itemRotorBloodSteel
0 1 354 612 201 -
@miscutils:itemRotorBotmium
0 1 355 612 201 -
@miscutils:itemRotorCelestialTungsten
0 1 356 612 201 -
@miscutils:itemRotorChromaticGlass
0 1 357 612 201 -
@miscutils:itemRotorCinobiteA243
0 1 358 612 201 -
@miscutils:itemRotorDragonblood
0 1 360 612 201 -
@miscutils:itemRotorEglinSteel
0 1 361 612 201 -
@miscutils:itemRotorEnergyCrystal
0 1 362 612 201 -
@miscutils:itemRotorGermanium
0 1 364 612 201 -
@miscutils:itemRotorGrisium
0 1 365 612 201 -
@miscutils:itemRotorHS188A
0 1 366 612 201 -
@miscutils:itemRotorHastelloyC276
0 1 367 612 201 -
@miscutils:itemRotorHastelloyN
0 1 368 612 201 -
@miscutils:itemRotorHastelloyW
0 1 369 612 201 -
@miscutils:itemRotorHastelloyX
0 1 207 612 201 -
@miscutils:itemRotorHeLiCoPtEr
0 1 370 612 201 -
@miscutils:itemRotorHypogen
0 1 371 612 201 -
@miscutils:itemRotorIncoloy020
0 1 372 612 201 -
@miscutils:itemRotorIncoloyDS
0 1 373 612 201 -
@miscutils:itemRotorIncoloyMA956
0 1 374 612 201 -
@miscutils:itemRotorInconel625
0 1 375 612 201 -
@miscutils:itemRotorInconel690
0 1 205 612 201 -
@miscutils:itemRotorInconel792
0 1 206 612 201 -
@miscutils:itemRotorIodine
0 1 377 612 201 -
@miscutils:itemRotorLafiumCompound
0 1 378 612 201 -
@miscutils:itemRotorLaurenium
0 1 379 612 201 -
@miscutils:itemRotorMaragingSteel250
0 1 381 612 201 -
@miscutils:itemRotorMaragingSteel300
0 1 203 612 201 -
@miscutils:itemRotorMaragingSteel350
0 1 204 612 201 -
@miscutils:itemRotorNiobiumCarbide
0 1 383 612 201 -
@miscutils:itemRotorNitinol60
0 1 384 612 201 -
@miscutils:itemRotorOctiron
0 1 385 612 201 -
@miscutils:itemRotorPikyonium64B
0 1 386 612 201 -
@miscutils:itemRotorPotin
0 1 202 612 201 -
@miscutils:itemRotorQuantum
0 1 390 612 201 -
@miscutils:itemRotorRhenium
0 1 392 612 201 -
@miscutils:itemRotorSelenium
0 1 394 612 201 -
@miscutils:itemRotorSiliconCarbide
0 1 395 612 201 -
@miscutils:itemRotorStaballoy
0 1 198 612 201 -
@miscutils:itemRotorStellite
0 1 396 612 201 -
@miscutils:itemRotorTalonite
0 1 397 612 201 -
@miscutils:itemRotorTantalloy60
0 1 199 612 201 -
@miscutils:itemRotorTantalloy61
0 1 200 612 201 -
@miscutils:itemRotorTantalumCarbide
0 1 398 612 201 -
@miscutils:itemRotorThallium
0 1 400 612 201 -
@miscutils:itemRotorTitansteel
0 1 401 612 201 -
@miscutils:itemRotorTriniumNaquadahCarbonite
0 1 197 612 201 -
@miscutils:itemRotorTriniumTitaniumAlloy
0 1 403 612 201 -
@miscutils:itemRotorTumbaga
0 1 404 612 201 -
@miscutils:itemRotorTungstenTitaniumCarbide
0 1 405 612 201 -
@miscutils:itemRotorWatertightSteel
0 1 408 612 201 -
@miscutils:itemRotorZeron100
0 1 409 612 201 -
@miscutils:itemRotorZirconiumCarbide
0 1 410 612 201 -
@miscutils:itemScrewAbyssalAlloy
0 1 345 18 202 -
@miscutils:itemScrewArcanite
0 1 348 18 202 -
@miscutils:itemScrewArceusAlloy2B
0 1 349 18 202 -
@miscutils:itemScrewAstralTitanium
0 1 350 18 202 -
@miscutils:itemScrewBlackMetal
0 1 352 18 202 -
@miscutils:itemScrewBloodSteel
0 1 354 18 202 -
@miscutils:itemScrewBotmium
0 1 355 18 202 -
@miscutils:itemScrewCelestialTungsten
0 1 356 18 202 -
@miscutils:itemScrewChromaticGlass
0 1 357 18 202 -
@miscutils:itemScrewCinobiteA243
0 1 358 18 202 -
@miscutils:itemScrewDragonblood
0 1 360 18 202 -
@miscutils:itemScrewEglinSteel
0 1 361 18 202 -
@miscutils:itemScrewEnergyCrystal
0 1 362 18 202 -
@miscutils:itemScrewGermanium
0 1 364 18 202 -
@miscutils:itemScrewGrisium
0 1 365 18 202 -
@miscutils:itemScrewHS188A
0 1 366 18 202 -
@miscutils:itemScrewHastelloyC276
0 1 367 18 202 -
@miscutils:itemScrewHastelloyN
0 1 368 18 202 -
@miscutils:itemScrewHastelloyW
0 1 369 18 202 -
@miscutils:itemScrewHastelloyX
0 1 207 18 202 -
@miscutils:itemScrewHeLiCoPtEr
0 1 370 18 202 -
@miscutils:itemScrewHypogen
0 1 371 18 202 -
@miscutils:itemScrewIncoloy020
0 1 372 18 202 -
@miscutils:itemScrewIncoloyDS
0 1 373 18 202 -
@miscutils:itemScrewIncoloyMA956
0 1 374 18 202 -
@miscutils:itemScrewInconel625
0 1 375 18 202 -
@miscutils:itemScrewInconel690
0 1 205 18 202 -
@miscutils:itemScrewInconel792
0 1 206 18 202 -
@miscutils:itemScrewIodine
0 1 377 18 202 -
@miscutils:itemScrewLafiumCompound
0 1 378 18 202 -
@miscutils:itemScrewLaurenium
0 1 379 18 202 -
@miscutils:itemScrewMaragingSteel250
0 1 381 18 202 -
@miscutils:itemScrewMaragingSteel300
0 1 203 18 202 -
@miscutils:itemScrewMaragingSteel350
0 1 204 18 202 -
@miscutils:itemScrewNiobiumCarbide
0 1 383 18 202 -
@miscutils:itemScrewNitinol60
0 1 384 18 202 -
@miscutils:itemScrewOctiron
0 1 385 18 202 -
@miscutils:itemScrewPikyonium64B
0 1 386 18 202 -
@miscutils:itemScrewPotin
0 1 202 18 202 -
@miscutils:itemScrewQuantum
0 1 390 18 202 -
@miscutils:itemScrewRhenium
0 1 392 18 202 -
@miscutils:itemScrewSelenium
0 1 394 18 202 -
@miscutils:itemScrewSiliconCarbide
0 1 395 18 202 -
@miscutils:itemScrewStaballoy
0 1 198 18 202 -
@miscutils:itemScrewStellite
0 1 396 18 202 -
@miscutils:itemScrewTalonite
0 1 397 18 202 -
@miscutils:itemScrewTantalloy60
0 1 199 18 202 -
@miscutils:itemScrewTantalloy61
0 1 200 18 202 -
@miscutils:itemScrewTantalumCarbide
0 1 398 18 202 -
@miscutils:itemScrewThallium
0 1 400 18 202 -
@miscutils:itemScrewTitansteel
0 1 401 18 202 -
@miscutils:itemScrewTriniumNaquadahCarbonite
0 1 197 18 202 -
@miscutils:itemScrewTriniumTitaniumAlloy
0 1 403 18 202 -
@miscutils:itemScrewTumbaga
0 1 404 18 202 -
@miscutils:itemScrewTungstenTitaniumCarbide
0 1 405 18 202 -
@miscutils:itemScrewWatertightSteel
0 1 408 18 202 -
@miscutils:itemScrewZeron100
0 1 409 18 202 -
@miscutils:itemScrewZirconiumCarbide
0 1 410 18 202 -
@miscutils:itemSmallGearHypogen
0 1 371 144 198 -
@thaumicbases:voidBlock
0 1 114 1296 2 -
]===]
end
local function key(x)
  return x.name.."\t"..int(x.d+1).."\t"..tagKey(bytes(x.tag))
end
local plans,targets,problems={},{},0
local function issue(n,why)
  problems=problems+1
  if opt.skip then skip(n,why) else print("Slot "..n..": "..tostring(why)) end
end
local function inspect(n)
  local p=read(n)
  if not p then return end
  assert(next(p.ins),"No inputs")
  local out,q=nil,0
  for _,x in pairs(p.outs) do
    assert(x.d and (not out or key(out)==key(x)),"Needs one distinct item output")
    out=x; q=q+tonumber(x.q)
  end
  assert(out,"No output")
  int(q) -- validate the sum before adding the slot to the plan
  local k=key(out)
  local r={slot=n,old=p.ins,outs=p.outs,name=p.label,q=q,options={}}
  plans[#plans+1]=r
  targets[k]=targets[k] or {}
  table.insert(targets[k],r)
end
local count=0
for n=opt.slot or 1,opt.slot or 512 do
  local ok,err=pcall(inspect,n)
  if not ok then
    if not opt.slot and n>1 and tostring(err):lower():find("invalid slot",1,true) then break end
    issue(n,err)
    if n==1 and not opt.slot and not opt.skip then
      local m=tostring(err):lower()
      if m:find("argument") or m:find("side") or m:find("part") then
        error("Check the Adapter. For a multipart interface supply side=0..5.")
      end
    end
  end
  count=count+1
  if n%12==0 then os.sleep(0) end
end
print("Scanned "..count.." slots, "..#plans.." processing patterns.")
if #plans==0 then summary();print("No edits.");return end
local function lookup()
  local fluids,items,heads,rods={},{},{},{}
  local group,needed,lines=nil,{},0
  for k in pairs(targets) do needed[k:match("^(.-)\t")]=true end
  local function match(matches,quantity,fid,liters,iid)
    if not matches then return end
    local item=assert(items[iid])
    for _,r in ipairs(matches) do
      r.found=true
      if r.q%quantity==0 then
        local times=r.q/quantity
        if times>math.floor(9007199254740991/math.max(item.n,liters)) then
          r.overflow=true
        else
          local inputs={{name=assert(fluids[fid]),q=int(times*liters),tag="-"}}
          local tool
          if item.n>0 then
            inputs[2]={name=item.name,d=item.d,tag=item.tag,q=int(times*item.n)}
          else tool=item.name..":"..item.d end
          table.insert(r.options,{inputs=inputs,tool=tool})
        end
      end
    end
  end
  for line in catalog():gmatch("[^\r\n]+") do
    lines=lines+1
    if lines%300==0 then os.sleep(0) end
    local c=line:sub(1,1)
    if c=="@" then group=line:sub(2)
    elseif c=="F" then
      local id,name=line:match("^F(%d+) (.*)$"); fluids[id]=name
    elseif c=="I" then
      local id,name,d,n,t=line:match("^I(%d+) (%S+) (%d+) (%d+) (%S+)$")
      items[id]={name=name,d=tonumber(d),n=tonumber(n),tag=t}
    elseif c=="T" then
      local fid,t=line:match("^T(%d+) (%S+)$"); heads[t]=fid
    elseif c=="B" then
      local d,id,skip=line:match("^B(%d+) (%d+) (.*)$")
      rods[tonumber(d)]={id=id,skip=","..skip..","}
    elseif needed[group] then
      local d,q,f,l,i,tag=line:match("^(%d+) (%d+) (%d+) (%d+) (%d+) (%S+)$")
      local k=group.."\t"..int(tonumber(d)+1).."\t"..tag
      match(targets[k],tonumber(q),f,tonumber(l),i)
    end
  end
  for k,rs in pairs(targets) do
    local d,t=k:match("^TConstruct:BoltPart\t(%d+)\t(.+)$")
    if d then
      local rod,head=rods[tonumber(d)-1],heads[t]
      if rod and head and not rod.skip:find(","..head..",",1,true) then
        match(rs,1,head,144,rod.id)
      end
    end
  end
end
lookup()
local rows={}
for _,r in ipairs(plans) do
  local n=r.slot
  print("["..n.."] "..int(r.q).."x "..r.name)
  local chosen=picks[n]
  if not chosen then
    if #r.options==1 then chosen=1
    else
      for j,o in ipairs(r.options) do if eq(r.old,o.inputs) then chosen=j;break end end
    end
  end
  local optn=r.options[chosen]
  if not optn then
    if #r.options==0 then
      issue(n,r.overflow and "Scaled input outside exact Lua range." or
        r.found and "No whole recipe produces this exact quantity." or "No exact 2.9.1 output match (ID, damage, NBT).")
    else
      for j,o in ipairs(r.options) do print("  pick="..n..":"..j.." "..describe(o.inputs)) end
      issue(n,"Choose an option with pick="..n..":K")
    end
  elseif eq(r.old,optn.inputs) then print("  Already converted.")
  else
    print("  "..describe(optn.inputs))
    if optn.tool then print("  Machine supplies "..optn.tool) end
    rows[#rows+1]={slot=n,old=r.old,outs=r.outs,new=optn.inputs}
  end
end
print(#rows.." conversions, "..problems.." unresolved.")
if cmd~="apply" or #rows==0 then summary();print("No edits.");return end
assert(opt.skip or problems==0,"No edits. Use solid apply --skip-errors to convert resolved slots.")
local function backup()
  local n=1
  local function file() return shell.resolve("solid-"..address:sub(1,8).."-"..n..".bak") end
  while fs.exists(file()) do n=n+1 end
  local path=file()
  local data=ser.serialize({format="solid291v1",addr=address,side=opt.side,rows=rows})
  local f=assert(io.open(path,"wb"));assert(f:write(data));f:close()
  f=assert(io.open(path,"rb"));assert(f:read("*a")==data,"Backup write failed");f:close()
  assert(#loadBackup(path).rows==#rows)
  print("Undo with: solid undo "..path)
end
backup()
run(rows,false)

