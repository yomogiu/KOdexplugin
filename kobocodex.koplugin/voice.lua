-- A voice session owns a single panel and a snapshot of its source. Only Stop
-- authorizes a submission. A lost client stops renewing the Mac's recording lease.
local UIManager = require("ui/uimanager")
local NetworkMgr = require("ui/network/manager")
local json = require("json")

return function(KoboCodex, Selection)
    local function current(self, job)
        return self.voice_job==job and self.viewer==job.panel and not self.reader_closing
            and self.ui.document==job.context.document and self.selection_context==job.attachment
    end

    local function status(job, phase)
        job.phase=phase
        job.panel:setVoicePhase(phase,job.context)
    end

    local function clear(self, job)
        UIManager:unschedule(job.poll)
        UIManager:unschedule(job.expire)
        self.voice_job=nil
        status(job,nil)
    end

    local function cancelRemote(self, id)
        self:requestAsync("POST","/v1/voice",json.encode({action="cancel",jobId=id}),"voice",function() end)
    end

    function KoboCodex:cancelVoice()
        local job=self.voice_job
        if not job then return end
        clear(self, job)
        -- If a call is in flight its callback cancels after obtaining the ID.
        if job.id and self.network_kind~="voice" then cancelRemote(self, job.id) end
    end

    local function request(self, job, action)
        if not current(self,job) or self.network_kind=="voice" then return end
        self:requestAsync("POST","/v1/voice",json.encode({action=action,jobId=job.id}),"voice",function(ok,data)
            if not current(self,job) then
                if self.voice_job==job then clear(self,job) end
                local id=job.id or (ok and data.jobId)
                if id then cancelRemote(self,id) end
                return
            end
            if not ok then
                self:cancelVoice()
                self:requestError(data)
                return
            end
            if type(data.jobId)~="string" or (job.id and job.id~=data.jobId) then
                self:cancelVoice()
                self:message("Voice session changed. Nothing sent.")
                return
            end
            job.id=data.jobId
            if data.status=="complete" and job.stop_sent and type(data.text)=="string" and data.text:match("%S") then
                clear(self,job)
                -- Reuse the existing scoped prompt, retry ID and reply paths.
                -- A separate voice question leaves typed and handwritten drafts intact.
                self:send(data.text,{voice_context=job.context,preserve_composer=true})
            elseif data.status=="starting" and not job.stop_requested then
                UIManager:scheduleIn(0.4,job.poll)
            elseif data.status=="listening" and not job.stop_sent then
                if job.stop_requested then
                    job.stop_sent=true
                    request(self,job,"stop")
                else
                    status(job,"listening")
                    UIManager:scheduleIn(1,job.poll)
                end
            elseif data.status=="transcribing" and job.stop_sent then
                UIManager:scheduleIn(0.4,job.poll)
            else
                self:cancelVoice()
                self:message(data.error or "No voice question recorded. Nothing sent.")
            end
        end)
    end

    function KoboCodex:toggleVoice()
        local job=self.voice_job
        if job then
            if job.phase~="listening" then return end
            UIManager:unschedule(job.poll)
            job.stop_requested=true
            status(job,"transcribing")
            if self.network_kind~="voice" then
                job.stop_sent=true
                request(self,job,"stop")
            end
            return
        end
        if not self.viewer or not self.ui.document or self.reader_closing or self.state.active
            or self.recognition_job or (self.network_kind and self.network_kind~="refreshing") then return end
        local context,err=self.selection_context
        if not context then context,err=Selection.currentPage(self.ui) end
        if not context or context.document~=self.ui.document then
            self:message(err or "Detach the passage from the previous book first.")
            return
        end
        self:cancelRefresh()
        job={panel=self.viewer,context=context,attachment=self.selection_context}
        job.poll=function() request(self,job,"poll") end
        self.voice_job=job
        status(job,"starting")
        -- A dismissed Wi-Fi prompt must not leave Listen armed indefinitely.
        job.expire=function()
            if self.voice_job==job and not job.started then self:cancelVoice() end
        end
        UIManager:scheduleIn(20,job.expire)
        NetworkMgr:runWhenConnected(function()
            if not current(self,job) or job.started then return end
            UIManager:unschedule(job.expire)
            job.started=true
            request(self,job,"start")
        end)
    end
end
