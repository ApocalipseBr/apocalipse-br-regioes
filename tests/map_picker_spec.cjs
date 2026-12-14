const fs = require('node:fs');
const path = require('node:path');

module.exports = function testMapPicker(mod, run) {
    const source = fs.readFileSync(path.join(mod, '42.18/media/lua/client/RegionManager_MapPicker.lua'), 'utf8');
    const config = fs.readFileSync(path.join(mod, '42.18/media/lua/shared/RegionManager_Config.lua'), 'utf8');
    run(`
        isClient=function() return true end
        require=function() end
        RegionManager={Log=function() end}
        local function loadConfig() ${config} end
        loadConfig()
        UIFont={Small=1,Medium=2}
        getTextManager=function() return {getFontHeight=function() return 14 end} end
        getText=function(key) return key end
        ISPanel={}
        function ISPanel:derive(name)
            return setmetatable({name=name},{__index=self})
        end
        local function loadPicker() ${source} end
        loadPicker()
        local function entry(text)
            return {getText=function() return text end,setText=function(_,value) text=value end}
        end
        local picker=setmetatable({
            isEditMode=true,
            nameEntry=entry('Renamed region'),idEntry=entry('stable_id'),messageEntry=entry('Welcome'),
            maxHitsEntry=entry('7'),pvpMode={selected=1},forcedPvpMode={selected=1},
            chanceEntries={navigationChance=entry(''),normalVisionChance=entry('0'),hawkVisionChance=entry('75')},
            statusLabel={setName=function() end},coordLabel={setName=function() end}
        },{__index=ISRegionMapPicker})
        local props=picker:getPropertiesFromForm({navigationChance=90,normalVisionChance=50,pvpEnabled=false,memoryLongChance=65,custom='keep'})
        assert(props.navigationChance==nil and props.normalVisionChance==0 and props.hawkVisionChance==75)
        assert(props.memoryLongChance==65 and props.custom=='keep' and props.maxHits==7)
        assert(props.pvpEnabled==nil and props.announceEntry and not props.announceExit)
        picker.messageEntry:setText('   ')
        props=picker:getPropertiesFromForm({message='Old message',announceEntry=true,announceExit=true})
        assert(props.message=='' and not props.announceEntry and not props.announceExit)
        picker.messageEntry:setText(' Welcome ')
        props=picker:getPropertiesFromForm({announceEntry=false,announceExit=true})
        assert(props.message=='Welcome' and props.announceEntry and not props.announceExit)
        picker.pvpMode.selected=2
        assert(picker:getPropertiesFromForm().pvpEnabled==false)
        picker.pvpMode.selected=3
        assert(picker:getPropertiesFromForm().pvpEnabled==true)
        assert(picker:getPropertiesFromForm({forcedPvP=false}).forcedPvP==nil)
        picker.forcedPvpMode.selected=3
        assert(picker:getPropertiesFromForm().forcedPvP==false)
        picker.forcedPvpMode.selected=2
        assert(picker:getPropertiesFromForm().forcedPvP==true)
        picker.isEditMode=false; picker.forcedPvpMode.selected=1
        assert(picker:getPropertiesFromForm().forcedPvP==false,'new regions default to optional PvP')
        picker.isEditMode=true
        assert(picker:getPropertiesFromForm().forcedPvP==nil,'legacy nil must survive edit')
        picker.populationEntries={zombiePopulationTarget=entry('60'),
            zombiePopulationBudget=entry('120'),zombiePopulationInterval=entry('10')}
        picker.populationRespawnMode={selected=3}
        props=picker:getPropertiesFromForm({zombieRespawn=true,zombiePopulationMaxDensity=0.5,custom='keep'})
        assert(props.zombiePopulationTarget==60 and props.zombiePopulationMaxDensity==nil)
        assert(props.zombiePopulationBudget==120 and props.zombiePopulationInterval==10)
        assert(props.zombieRespawn==false and props.custom=='keep')
        picker.populationRespawnMode.selected=2
        assert(picker:getPropertiesFromForm().zombieRespawn==true)
        picker.populationRespawnMode.selected=1
        picker.populationEntries.zombiePopulationTarget:setText('')
        props=picker:getPropertiesFromForm({zombiePopulationTarget=100,zombieRespawn=true})
        assert(props.zombiePopulationTarget==nil and props.zombieRespawn==nil)
        picker.populationEntries.zombiePopulationTarget:setText('60')

        local mouseX,mouseY=0,0
        local centerX,centerY=100,200
        local zoomDelta
        local api={
            uiToWorldX=function(_,x,y,zoom,cx,cy) return (cx or centerX)+x end,
            uiToWorldY=function(_,x,y,zoom,cx,cy) return (cy or centerY)+y end,
            getCenterWorldX=function() return centerX end,getCenterWorldY=function() return centerY end,
            getZoomF=function() return 17 end,
            centerOn=function(_,x,y) centerX,centerY=x,y end,
            zoomAt=function(_,x,y,del) zoomDelta=del end
        }
        local widget=setmetatable({picker=picker,mapAPI=api,width=400,height=300,
            getMouseX=function() return mouseX end,getMouseY=function() return mouseY end},
            {__index=ISRegionMapWidget})
        picker.mapWidget=widget
        -- Default left drag pans; it must never mutate the region.
        picker.point1={x=11,y=22}; picker.point2={x=33,y=44}
        widget:onMouseDown(10,20)
        mouseX,mouseY=12,22
        widget:onMouseMove(2,2)
        assert(centerX==100 and centerY==200)
        mouseX,mouseY=40,60
        widget:onMouseMove(28,38)
        assert(centerX==70 and centerY==160)
        widget:onMouseUpOutside(40,60)
        assert(not widget.dragging and picker.point1.x==11 and picker.point2.x==33)
        widget:onMouseWheel(1)
        assert(zoomDelta==1)
        -- Drawing uses world coordinates, supports reverse drags and outside releases.
        picker.drawingDrag=true
        widget:onMouseDown(100,100)
        assert(picker.point1.x==170 and picker.point1.y==260)
        mouseX,mouseY=-20,400
        widget:onMouseMoveOutside(-120,300)
        assert(picker.point2.x==70 and picker.point2.y==460)
        widget:onMouseUpOutside(-20,400)
        assert(not picker.drawingDrag and not widget.drawing)
        assert(picker.selectionState==2)
        local previous1,previous2=picker.point1,picker.point2
        picker:onReset()
        widget:onMouseDown(50,50)
        widget:onRightMouseUp(60,60)
        assert(picker.point1==previous1 and picker.point2==previous2 and not picker.drawingDrag)

        local sent
        getPlayer=function() return {Say=function() end,getAccessLevel=function() return 'admin' end} end
        sendClientCommand=function(player,module,command,args) sent={command=command,args=args} end
        local enable=function() end
        picker.resetBtn={setEnable=enable}; picker.submitBtn={setEnable=enable}; picker.cancelBtn={setEnable=enable}
        picker.isEditMode=true
        picker.editRegion={id='stable_id',z=2,enabled=false,categories={'PVP'},customProperties={custom='keep'}}
        picker.editOriginalId='stable_id'
        picker:onSubmit()
        assert(sent.command=='UpdateRegion' and sent.args.id=='stable_id' and sent.args.originalId=='stable_id')
        assert(sent.args.z==2 and sent.args.enabled==false and sent.args.categories[1]=='PVP' and sent.args.customProperties.custom=='keep')
        assert(sent.args.customProperties.zombiePopulationTarget==60 and sent.args.customProperties.forcedPvP==nil)
        picker:setPending(nil)
        picker.populationEntries.zombiePopulationTarget:setText('5000')
        picker:onSubmit()
        assert(sent and sent.args.customProperties.zombiePopulationTarget==5000)
        picker:setPending(nil)
        for key,badValues in pairs({zombiePopulationTarget={'5001','1.5','nan','-1'},
            zombiePopulationBudget={'5001','0.5'},
            zombiePopulationInterval={'0','86401','inf'}}) do
            local old=picker.populationEntries[key]:getText()
            for _,bad in ipairs(badValues) do
                sent=nil; picker.populationEntries[key]:setText(bad); picker:onSubmit()
                assert(sent==nil,'invalid population value accepted: '..key..'='..bad)
            end
            picker.populationEntries[key]:setText(old)
        end
        picker.isEditMode=false; picker.forcedPvpMode.selected=3
        picker:onSubmit()
        assert(sent.command=='AddRegion' and sent.args.customProperties.forcedPvP==false)
        picker.isEditMode=true
        picker:setPending(nil)
        sent=nil
        picker.chanceEntries.navigationChance=entry('101')
        picker:onSubmit()
        assert(sent==nil)
        picker.chanceEntries.navigationChance=entry('invalid')
        picker:onSubmit()
        assert(sent==nil)
        picker.chanceEntries.navigationChance=entry('0')
        picker.drawingDrag=true
        picker:onSubmit()
        assert(sent==nil)
        -- Native panels scroll with negative offsets.
        local scroll=0
        local form=setmetatable({height=100,getScrollHeight=function() return 300 end,
            getYScroll=function() return scroll end,setYScroll=function(_,v) scroll=v end,updateScrollbars=function() end},
            {__index=ISRegionMapFormPanel})
        form:onMouseWheel(-1)
        assert(scroll==-28)
        form:onMouseWheel(-100)
        assert(scroll==-200)
        form:onMouseWheel(100)
        assert(scroll==0)
    `, '42.18 map picker input and property round trips');

    run(`
        isClient=function() return true end
        require=function() end
        RegionManager={Log=function() end,Client={zoneData={
            {id='east',name='East',z=2,pvpEnabled=true,forcedPvP=false,categories={'PVP','SPRINTERS'},
                bounds={minX=20,maxX=29,minY=40,maxY=49},customProperties={sprinterChance=5},
                properties={sprinterChance=80,zombieRespawn=false,lootModifier=0,
                    message='Welcome to the region ' .. string.rep('W', 1200)}},
            {id='auto',name='Auto',isAutoGenerated=true,bounds={minX=0,maxX=19,minY=0,maxY=19}}
        }}}
        local function loadConfig() ${config} end
        loadConfig()
        UIFont={Small=1,Medium=2}
        local function measure(_,_,text) return #text * 8 end
        getTextManager=function() return {getFontHeight=function() return 14 end,MeasureStringX=measure} end
        getText=function(key) return key end
        local function noop() end
        local element={
            initialise=noop,instantiate=noop,createChildren=noop,addChild=noop,
            removeChild=noop,setScrollChildren=noop,
            addScrollBars=function(self) self.vscroll={getWidth=function() return 17 end} end,
            setScrollHeight=function(self,value) self.scrollHeight=value end,
            getScrollHeight=function(self) return self.scrollHeight end,
            setYScroll=function(self,value) self.scrollY=value end,
            getYScroll=function(self) return self.scrollY or 0 end,
            updateScrollbars=noop,addOption=noop,addToUIManager=noop,removeFromUIManager=noop,
            setVisible=function(self,value) self.visible=value end,
            setEnable=function(self,value) self.enabled=value end,
            setX=function(self,value) self.x=value end,
            setName=function(self,value) self.name=value end,
            setText=function(self,value) self.text=value end,
            getText=function(self) return self.text end,
            clear=function(self) self.items={} end,
            addItem=function(self,label,data) self.items[#self.items+1]={item=data,text=label} end,
            setOnMouseDownFunction=function(self,target,callback) self.target,self.click=target,callback end
        }
        function element:new(x,y,w,h)
            return setmetatable({x=x,y=y,width=w,height=h,items={}},{__index=self})
        end
        function element:derive()
            return setmetatable({},{__index=self})
        end
        ISPanel=element
        ISLabel=element; ISScrollingListBox=element; ISButton=element; ISComboBox=element
        ISTextEntryBox=element:derive()
        function ISTextEntryBox:new(text,x,y,w,h)
            local child=element.new(self,x,y,w,h)
            child.text=text
            return child
        end
        local centerX,centerY
        local api={setMapItem=noop,setBoundsFromWorld=noop,setBoolean=noop,setZoom=noop,resetView=noop,
            getSymbolsAPIv2=function() return {initDefaultAnnotations=noop} end,
            centerOn=function(_,x,y) centerX,centerY=x,y end}
        UIWorldMap={new=function() return {
            getAPIv3=function() return api end,getAPIv1=function() return api end,
            setX=noop,setY=noop,setWidth=noop,setHeight=noop,setDoStencil=noop
        } end}
        MapItem={getSingleton=noop}
        MapUtils={initDefaultMapData=noop,initDefaultStreetData=noop,initDefaultStyleV3=noop}
        local function loadPicker() ${source} end
        loadPicker()
        local level='None'
        local player={getAccessLevel=function() return level end,getX=function() return 100 end,
            getY=function() return 200 end,Say=noop}
        local function open()
            local panel=ISRegionMapPicker:new(0,0,1000,600)
            panel.player=player
            panel:createChildren()
            RegionManager.MapPicker.instance=panel
            return panel
        end
        local panel=open()
        assert(panel.browsing and centerX==100 and centerY==200)
        assert(panel.regionList.visible and #panel.regionList.items==1 and not panel.editBtn)
        local details=panel.regionDetails
        assert(details.visible and details.y>panel.regionList.y+panel.regionList.height)
        assert(panel.regionList.height==math.floor((panel.regionList.height+details.height)*0.6))
        assert(details.lines[2]=='UI_RMMP_DetailsSelectRegion')
        panel:beginEdit()
        assert(panel.browsing and panel.mapWidget:onRightMouseUp(5,5),'viewer must remain read-only')
        local list=panel.regionList
        list.click(list.target,list.items[1].item)
        assert(centerX==25 and centerY==45)
        local detailsText=table.concat(details.lines,'|')
        assert(detailsText:find('UI_RMMP_LblSprinter: 80',1,true))
        assert(detailsText:find('UI_RMMP_ForcedPVPNo',1,true))
        assert(detailsText:find('UI_RMMP_PopulationRespawn: UI_No',1,true))
        assert(detailsText:find('Loot Modifier: 0',1,true))
        assert(detailsText:find('Welcome to the region|',1,true))
        local wrappedWord={}
        for _,line in ipairs(details.lines) do
            assert(measure(nil,nil,line)<=details.width-16-17,'details line exceeds the available width')
            if line:match('^W+$') then wrappedWord[#wrappedWord+1]=line end
        end
        assert(table.concat(wrappedWord)==string.rep('W',1200),'word wrapping should preserve the entire value')
        assert(details:getScrollHeight()>details.height)
        details:onMouseWheel(-1)
        assert(details:getYScroll()==-28)
        RegionManager.Client.zoneData[1].properties.sprinterChance=90
        RegionManager.MapPicker.OnServerCommand('AllZoneBoundaries',{})
        assert(list.selected==1 and table.concat(details.lines,'|'):find('UI_RMMP_LblSprinter: 90',1,true))

        level='admin'
        panel=open()
        local map=panel.mapWidget
        panel:beginEdit(panel.regionList.items[1].item)
        assert(not panel.browsing and not panel.regionList.visible and not panel.regionDetails.visible
            and panel.formPanel and panel.deleteBtn)
        assert(panel.editRegion.z==2 and panel.mapWidget==map)
        local command
        sendClientCommand=function(_,_,name) command=name end
        panel:onSubmit()
        assert(command=='UpdateRegion' and panel.pending)
        RegionManager.MapPicker.OnServerCommand('RegionUpdateFailed',{})
        assert(not panel.browsing and not panel.pending and panel.submitBtn.enabled)
        panel:onSubmit()
        RegionManager.MapPicker.OnServerCommand('RegionUpdated',{id='east'})
        assert(panel.browsing and panel.mapWidget==map and panel.regionList.selected==1)
        panel:beginEdit()
        assert(panel.drawingDrag and not panel.deleteBtn)
        panel:setPending('RegionAdd')
        RegionManager.Client.zoneData[2]={id='west',name='West',bounds={minX=1,maxX=2,minY=1,maxY=2}}
        RegionManager.MapPicker.OnServerCommand('AllZoneBoundaries',{})
        RegionManager.MapPicker.OnServerCommand('RegionAdded',{id='west'})
        assert(panel.browsing and panel.regionList.selected==2 and not panel.formPanel)
        panel:beginEdit(panel.regionList.items[2].item)
        panel:onDelete()
        assert(command=='DeleteRegion')
        RegionManager.Client.zoneData[2]=nil
        RegionManager.MapPicker.OnServerCommand('RegionDeleted',{id='west'})
        assert(panel.browsing and #panel.regionList.items==1 and panel.regionList.selected==0)
        assert(panel.regionDetails.visible and panel.regionDetails.lines[2]=='UI_RMMP_DetailsSelectRegion')
    `, '42.18 shared region map browser and admin workflow');

    const tick = fs.readFileSync(path.join(mod, '42.18/media/lua/client/RegionManager_ClientTick.lua'), 'utf8');
    run(`
        isServer=function() return false end
        require=function() end
        UIFont={Medium=1}
        local onTick
        Events={
            OnTick={Add=function(fn) onTick=fn end},
            OnCreatePlayer={Add=function() end},
            OnServerCommand={Add=function() end}
        }
        local x,y=5,5
        local messages={}
        local player={getX=function() return x end,getY=function() return y end,
            Say=function(_,message) messages[#messages+1]=message end}
        getPlayer=function() return player end
        local zone={id='test',name='Test',bounds={minX=0,minY=0,maxX=10,maxY=10},
            message='Welcome',announceEntry=false,announceExit=true}
        RegionManager={Log=function() end,Client={zoneData={zone}}}
        local function loadTick() ${tick} end
        loadTick()
        RegionManager.ClientTick.setTickInterval(1)
        local entries,exits=0,0
        RegionManager.ClientTick.registerModule({name='observer',
            onZoneEntered=function() entries=entries+1 end,
            onZoneExited=function() exits=exits+1 end})
        onTick()
        assert(#messages==1 and messages[1]=='Welcome' and entries==1)
        onTick()
        assert(#messages==1 and entries==1)
        x=20
        onTick()
        assert(#messages==1 and exits==1)
        x=5
        onTick()
        assert(#messages==2 and entries==2)
        for _,message in ipairs({'','   ','\\t\\n',false}) do
            x=20; onTick()
            zone.message=message
            zone.announceEntry=true
            x=5; onTick()
            assert(#messages==2)
        end
        x=20; onTick()
        zone.message=nil
        x=5; onTick()
        assert(#messages==2 and entries==7 and exits==6)
    `, '42.18 entry-only region messages');

    const pvp = fs.readFileSync(path.join(mod, '42.18/media/lua/client/RegionManager_PVP.lua'), 'utf8');
    run(`
        isServer=function() return false end
        require=function() end
        local output={}
        print=function(message) output[#output+1]=message end
        local function loadConfig() ${config} end
        loadConfig()
        RegionManager.Log('test','hidden')
        SandboxVars={RegionManager={DebugMode=false}}
        RegionManager.Log('test','hidden')
        assert(#output==0)
        local module
        RegionManager.ClientTick={registerModule=function(value) module=value end}
        Events={OnGameStart={Add=function(fn) fn() end}}
        local function loadPvp() ${pvp} end
        loadPvp()
        local toggles=0
        local safety={isEnabled=function() return true end,getToggle=function() return 0 end,
            setCooldown=function() end,toggleSafety=function() toggles=toggles+1 end}
        local player={getSafety=function() return safety end}
        module.onTick(player,{{pvpEnabled=true,forcedPvP=false}})
        assert(#output==0)
        SandboxVars.RegionManager.DebugMode=true
        module.onTick(player,{{pvpEnabled=true}})
        assert(#output==2 and toggles==1,'policy transition and request should log when enabled')
        module.onTick(player,{{pvpEnabled=true}})
        assert(#output==2,'unchanged policy must not flood logs')
        SandboxVars.RegionManager.DebugMode=false
        module.onTick(player,{{pvpEnabled=false}})
        assert(#output==2,'turning debug off must silence logs immediately')
    `, '42.18 sandbox debug gating and PvP transition logging');
};
