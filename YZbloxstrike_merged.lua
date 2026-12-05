-- ============================================================================
-- ZB 合并模块  Start
-- HitEffect / ScopeEffect / ActiveFeatures(Hotkeys) / DynamicIsland
-- ============================================================================

_G.ZB = _G.ZB or {
	notifyOnToggle = true,   -- 开关功能时在灵动岛弹提示
	tag = "ZB",              -- 名字前缀标签，显示为 [ZB] 功能名；设 "" 取消
	hitEffect = true,        -- 命中火花
	scopeOverlay = true,     -- 圆形开镜遮罩
	hotkeys = true,          -- 左上功能列表
}

-- >>>>>>>>>>>>>>>>>> HitEffect.lua
do
--[[
	HitEffect.lua - Roblox 击中特效系统 (类似 neverlose)
	
	功能：
	- 击中墙面/玩家时产生火花粒子
	- 可自定义火花颜色、数量、大小
	- 火花炸开散落，落地弹跳 2 次后消失
	- 支持击中标记、击杀特效区分
	- 轻量级，无外部依赖
]]

local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local HitEffect = {}
HitEffect.__index = HitEffect

-- 默认配置
local DEFAULT_CONFIG = {
	-- 火花基础设置
	sparkCount = 12,              -- 火花数量
	sparkColor = Color3.fromRGB(255, 180, 40),  -- 火花颜色 (金黄色)
	sparkSize = 0.15,             -- 火花大小
	sparkLifetime = 0.8,          -- 火花存活时间(秒)
	
	-- 物理参数
	explosionForce = 25,          -- 炸开初速度
	gravity = 196.2,              -- 重力加速度
	bounceDamping = 0.45,         -- 落地弹跳阻尼 (0.45 ≈ 弹两次明显)
	groundYOffset = 0.05,         -- 地面检测偏移
	
	-- 视觉参数
	trailLength = 0.3,            -- 拖尾长度
	fadeOutTime = 0.2,            -- 淡出时间
	emissionRate = 0,             -- 持续发射率 (0 = 一次性爆发)
	
	-- 击杀特效区分
	killColor = Color3.fromRGB(255, 70, 90),    -- 击杀颜色 (红色)
	killSparkCount = 20,          -- 击杀火花数量
	killScale = 1.4,              -- 击杀缩放
	
	-- 高级
	useWorldSpace = true,         -- 使用世界坐标
	collisionGroup = "Sparks",    -- 碰撞组
	debugMode = false,            -- 调试模式
}

-- 火花粒子池 (对象复用)
local sparkPool = {}
local poolSize = 0
local MAX_POOL_SIZE = 200

-- 创建单个火花粒子
local function createSparkPart(config)
	local part = Instance.new("Part")
	part.Name = "HitSpark"
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Size = Vector3.new(config.sparkSize, config.sparkSize, config.sparkSize)
	part.Color = config.sparkColor
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	part.CastShadow = false
	part.Transparency = 0
	
	-- 发光效果
	local light = Instance.new("PointLight")
	light.Color = config.sparkColor
	light.Brightness = 2
	light.Range = 3
	light.Shadows = false
	light.Parent = part
	
	-- 拖尾
	local attachment0 = Instance.new("Attachment")
	attachment0.Name = "TrailAttachment0"
	attachment0.Position = Vector3.new(0, 0, 0)
	attachment0.Parent = part
	
	local attachment1 = Instance.new("Attachment")
	attachment1.Name = "TrailAttachment1"
	attachment1.Position = Vector3.new(0, 0, -config.trailLength)
	attachment1.Parent = part
	
	local trail = Instance.new("Trail")
	trail.Name = "SparkTrail"
	trail.Attachment0 = attachment0
	trail.Attachment1 = attachment1
	trail.Color = ColorSequence.new(config.sparkColor)
	trail.Lifetime = config.sparkLifetime * 0.6
	trail.MinLength = 0
	trail.MaxLength = config.trailLength * 2
	trail.WidthScale = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(1, 0)
	})
	trail.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1)
	})
	trail.LightEmission = 1
	trail.LightInfluence = 0
	trail.Parent = part
	
	part._trail = trail
	part._light = light
	part._config = config
	
	return part
end

-- 从池获取火花
local function getSpark(config)
	if #sparkPool > 0 then
		local spark = table.remove(sparkPool)
		-- 更新配置
		spark.Size = Vector3.new(config.sparkSize, config.sparkSize, config.sparkSize)
		spark.Color = config.sparkColor
		spark._light.Color = config.sparkColor
		spark._trail.Color = ColorSequence.new(config.sparkColor)
		spark._config = config
		spark.Transparency = 0
		spark._light.Enabled = true
		spark._trail.Enabled = true
		return spark
	end
	
	if poolSize < MAX_POOL_SIZE then
		poolSize = poolSize + 1
		return createSparkPart(config)
	end
	
	-- 池满了直接创建临时对象 (不加入池)
	return createSparkPart(config)
end

-- 回收火花到池
local function returnSpark(spark)
	spark._trail.Enabled = false
	spark._light.Enabled = false
	spark.Parent = nil
	if #sparkPool < MAX_POOL_SIZE then
		table.insert(sparkPool, spark)
	end
end

-- 计算随机方向向量 (半球分布)
local function randomHemisphereDirection(normal, spread)
	spread = spread or 1
	local u = math.random()
	local v = math.random()
	
	local theta = 2 * math.pi * u
	local phi = math.acos(1 - v * spread)
	
	local x = math.sin(phi) * math.cos(theta)
	local y = math.sin(phi) * math.sin(theta)
	local z = math.cos(phi)
	
	local dir = Vector3.new(x, y, z)
	
	-- 如果有法线，将方向偏向法线方向
	if normal then
		dir = (dir + normal * 0.5).Unit
	end
	
	return dir
end

-- 射线检测地面高度
local function getGroundY(position, ignoreList)
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	rayParams.FilterDescendantsInstances = ignoreList or {}
	rayParams.IgnoreWater = true
	
	local result = workspace:Raycast(
		position + Vector3.new(0, 5, 0),
		Vector3.new(0, -50, 0),
		rayParams
	)
	
	return result and result.Position.Y or (position.Y - 10)
end

-- 主击中效果函数
function HitEffect.Create(hitPosition, hitNormal, config, isKill)
	config = config or {}
	
	-- 合并配置
	local finalConfig = {}
	for k, v in pairs(DEFAULT_CONFIG) do
		finalConfig[k] = config[k] ~= nil and config[k] or v
	end
	
	-- 击杀特效覆盖
	if isKill then
		finalConfig.sparkColor = config.killColor or finalConfig.killColor
		finalConfig.sparkCount = math.floor(finalConfig.sparkCount * (config.killScale or finalConfig.killScale))
		finalConfig.sparkSize = finalConfig.sparkSize * (config.killScale or finalConfig.killScale)
		finalConfig.explosionForce = finalConfig.explosionForce * 1.3
	end
	
	local sparks = {}
	local groundY = getGroundY(hitPosition)
	local startTime = tick()
	
	-- 创建火花
	for i = 1, finalConfig.sparkCount do
		local spark = getSpark(finalConfig)
		spark.CFrame = CFrame.new(hitPosition)
		spark.Parent = workspace
		
		-- 初始速度 (炸开效果)
		local dir = randomHemisphereDirection(hitNormal, 0.8)
		local speed = finalConfig.explosionForce * (0.7 + math.random() * 0.6)
		local velocity = dir * speed
		
		-- 增加一点随机旋转
		spark.CFrame = spark.CFrame * CFrame.Angles(
			math.random() * math.pi,
			math.random() * math.pi,
			math.random() * math.pi
		)
		
		table.insert(sparks, {
			part = spark,
			velocity = velocity,
			spawnTime = startTime,
			bounceCount = 0,
			groundY = groundY,
			config = finalConfig,
		})
	end
	
	-- 物理模拟循环
	local connection
	connection = RunService.Heartbeat:Connect(function(deltaTime)
		local currentTime = tick()
		local allDead = true
		
		for _, sparkData in ipairs(sparks) do
			local spark = sparkData.part
			local cfg = sparkData.config

			-- 已被回收 / 已脱离场景：跳过
			if spark.Parent then
				local age = currentTime - sparkData.spawnTime

				if age >= cfg.sparkLifetime then
					-- 生命周期结束
					returnSpark(spark)
				else
					allDead = false

					-- 物理更新
					local pos = spark.Position
					local vel = sparkData.velocity

					-- 重力
					vel = vel - Vector3.new(0, cfg.gravity * deltaTime, 0)

					-- 新位置
					local newPos = pos + vel * deltaTime

					-- 地面碰撞检测
					if newPos.Y <= sparkData.groundY + cfg.groundYOffset then
						newPos = Vector3.new(newPos.X, sparkData.groundY + cfg.groundYOffset, newPos.Z)

						if sparkData.bounceCount < 2 then
							-- 弹跳
							vel = Vector3.new(vel.X * cfg.bounceDamping, -vel.Y * cfg.bounceDamping, vel.Z * cfg.bounceDamping)
							sparkData.bounceCount = sparkData.bounceCount + 1
							sparkData.velocity = vel
						else
							-- 停止移动，开始淡出
							vel = Vector3.new(0, 0, 0)
							sparkData.velocity = vel
						end
					else
						sparkData.velocity = vel
					end

					-- 更新位置
					spark.CFrame = CFrame.new(newPos) * (spark.CFrame - spark.Position)

					-- 淡出效果 (最后 fadeOutTime 秒)
					local fadeProgress = math.max(0, (age - (cfg.sparkLifetime - cfg.fadeOutTime)) / cfg.fadeOutTime)
					spark.Transparency = fadeProgress
					spark._light.Brightness = 2 * (1 - fadeProgress)
					spark._trail.Transparency = NumberSequence.new({
						NumberSequenceKeypoint.new(0, fadeProgress),
						NumberSequenceKeypoint.new(1, 1)
					})
				end
			end
		end
		
		if allDead then
			connection:Disconnect()
		end
	end)
	
	return {
		stop = function()
			if connection then
				connection:Disconnect()
			end
			for _, sparkData in ipairs(sparks) do
				if sparkData.part and sparkData.part.Parent then
					returnSpark(sparkData.part)
				end
			end
		end
	}
end

-- 便捷函数：击中玩家/墙面
function HitEffect.OnHit(hitPosition, hitNormal, options)
	options = options or {}
	return HitEffect.Create(hitPosition, hitNormal, options, false)
end

function HitEffect.OnKill(hitPosition, hitNormal, options)
	options = options or {}
	return HitEffect.Create(hitPosition, hitNormal, options, true)
end

-- 预设配置
HitEffect.Presets = {
	neverlose = {
		sparkCount = 14,
		sparkColor = Color3.fromRGB(255, 165, 0),
		sparkSize = 0.12,
		sparkLifetime = 0.9,
		explosionForce = 28,
		bounceDamping = 0.4,
		trailLength = 0.4,
		killColor = Color3.fromRGB(255, 50, 70),
		killSparkCount = 22,
		killScale = 1.5,
	},
	
	subtle = {
		sparkCount = 6,
		sparkColor = Color3.fromRGB(255, 200, 100),
		sparkSize = 0.08,
		sparkLifetime = 0.5,
		explosionForce = 15,
		bounceDamping = 0.3,
		trailLength = 0.2,
	},
	
	intense = {
		sparkCount = 25,
		sparkColor = Color3.fromRGB(255, 140, 0),
		sparkSize = 0.18,
		sparkLifetime = 1.2,
		explosionForce = 35,
		bounceDamping = 0.5,
		trailLength = 0.6,
		killColor = Color3.fromRGB(255, 30, 60),
		killScale = 1.8,
	},
	
	-- 彩虹模式 (每次击中随机色)
	rainbow = {
		sparkCount = 16,
		sparkColor = Color3.fromHSV(math.random(), 1, 1),
		sparkSize = 0.15,
		sparkLifetime = 0.8,
		explosionForce = 30,
		bounceDamping = 0.45,
		trailLength = 0.4,
	},
}

-- 应用预设
function HitEffect.UsePreset(presetName)
	local preset = HitEffect.Presets[presetName]
	if preset then
		for k, v in pairs(preset) do
			DEFAULT_CONFIG[k] = v
		end
		return true
	end
	return false
end

-- 自定义默认配置
function HitEffect.SetDefaults(newDefaults)
	for k, v in pairs(newDefaults) do
		if DEFAULT_CONFIG[k] ~= nil then
			DEFAULT_CONFIG[k] = v
		end
	end
end

-- 清理池 (卸载时调用)
function HitEffect.Cleanup()
	for _, spark in ipairs(sparkPool) do
		spark:Destroy()
	end
	sparkPool = {}
	poolSize = 0
end

-- 调试可视化
function HitEffect.Debug(enabled)
	DEFAULT_CONFIG.debugMode = enabled
end

_G.HitEffect = HitEffect

end

-- >>>>>>>>>>>>>>>>>> ScopeEffect2.lua
do
--[[
	ScopeEffect（合并版）: 圆形开镜遮罩，纯 Frame 绘制，不依赖任何贴图资源
	- 圆形外全黑（4 块矩形 + 4 个角的阶梯条逼近圆弧）
	- 全屏十字准线（中间留缺口）+ 中心点
	- CanvasGroup 统一淡入淡出，避免逐帧改上百个透明度
	- 非阻塞：SetScoped 可以被每帧调用
]]

local ScopeEffect = {}
do
	local TweenService = game:GetService("TweenService")

	local CFG = {
		radius = 300,
		color = Color3.fromRGB(0, 0, 0),
		steps = 26,             -- 每个角的阶梯条数量（越大越圆）
		fadeTime = 0.12,
		showCross = true,
		crossColor = Color3.fromRGB(0, 0, 0),
		crossThick = 2,
		crossGap = 6,
		dot = true,
		dotSize = 3,
		dotColor = Color3.fromRGB(0, 0, 0),
		z = 5000,
	}

	local S = {
		gui = nil,
		group = nil,
		flat = false,
		blocks = {},
		strips = {},
		cross = {},
		dot = nil,
		scoped = false,
		built = false,
	}

	local function mk(class, props, parent)
		local o = Instance.new(class)
		for k, v in pairs(props) do o[k] = v end
		o.Parent = parent
		return o
	end

	local function clearStrips()
		for _, f in ipairs(S.strips) do
			if f then f:Destroy() end
		end
		S.strips = {}
	end

	local function relayout()
		if not S.group then return end
		local cam = workspace.CurrentCamera
		local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
		local W, H = vp.X, vp.Y
		local cx, cy = W / 2, H / 2
		local r = math.min(CFG.radius, cy - 4, cx - 4)
		if r < 20 then r = 20 end

		local top = S.blocks.top
		top.Position = UDim2.fromOffset(0, 0)
		top.Size = UDim2.fromOffset(W, math.max(0, cy - r))

		local bot = S.blocks.bottom
		bot.Position = UDim2.fromOffset(0, cy + r)
		bot.Size = UDim2.fromOffset(W, math.max(0, H - cy - r))

		local left = S.blocks.left
		left.Position = UDim2.fromOffset(0, cy - r)
		left.Size = UDim2.fromOffset(math.max(0, cx - r), r * 2)

		local right = S.blocks.right
		right.Position = UDim2.fromOffset(cx + r, cy - r)
		right.Size = UDim2.fromOffset(math.max(0, W - cx - r), r * 2)

		-- 四个角：用竖条逼近圆弧
		clearStrips()
		local n = math.max(6, CFG.steps)
		local step = r / n
		for i = 0, n - 1 do
			local dx = r - (i + 0.5) * step
			local sq = r * r - dx * dx
			local h = r - math.sqrt(math.max(0, sq))
			if h > 0.3 then
				local x = cx - r + i * step
				-- 左上 / 左下
				local a = mk("Frame", {
					BackgroundColor3 = CFG.color,
					BorderSizePixel = 0,
					ZIndex = CFG.z,
					Position = UDim2.fromOffset(x, cy - r),
					Size = UDim2.fromOffset(step + 1, h),
				}, S.group)
				local b = mk("Frame", {
					BackgroundColor3 = CFG.color,
					BorderSizePixel = 0,
					ZIndex = CFG.z,
					Position = UDim2.fromOffset(x, cy + r - h),
					Size = UDim2.fromOffset(step + 1, h),
				}, S.group)
				-- 右上 / 右下
				local x2 = cx + (i * step)
				local c = mk("Frame", {
					BackgroundColor3 = CFG.color,
					BorderSizePixel = 0,
					ZIndex = CFG.z,
					Position = UDim2.fromOffset(x2, cy - r),
					Size = UDim2.fromOffset(step + 1, h),
				}, S.group)
				local d = mk("Frame", {
					BackgroundColor3 = CFG.color,
					BorderSizePixel = 0,
					ZIndex = CFG.z,
					Position = UDim2.fromOffset(x2, cy + r - h),
					Size = UDim2.fromOffset(step + 1, h),
				}, S.group)

				S.strips[#S.strips + 1] = a
				S.strips[#S.strips + 1] = b
				S.strips[#S.strips + 1] = c
				S.strips[#S.strips + 1] = d
			end
		end

		-- 准星（贯穿全屏，中间留缺口；落在黑边上时天然不可见）
		local t = CFG.crossThick
		local g = CFG.crossGap
		local cTop, cBot, cLeft, cRight = S.cross[1], S.cross[2], S.cross[3], S.cross[4]
		if cTop then
			cTop.Position = UDim2.fromOffset(cx - t / 2, 0)
			cTop.Size = UDim2.fromOffset(t, math.max(0, cy - g))
			cBot.Position = UDim2.fromOffset(cx - t / 2, cy + g)
			cBot.Size = UDim2.fromOffset(t, math.max(0, H - cy - g))
			cLeft.Position = UDim2.fromOffset(0, cy - t / 2)
			cLeft.Size = UDim2.fromOffset(math.max(0, cx - g), t)
			cRight.Position = UDim2.fromOffset(cx + g, cy - t / 2)
			cRight.Size = UDim2.fromOffset(math.max(0, W - cx - g), t)
		end

		if S.dot then
			S.dot.Position = UDim2.fromOffset(cx - CFG.dotSize, cy - CFG.dotSize)
			S.dot.Size = UDim2.fromOffset(CFG.dotSize * 2, CFG.dotSize * 2)
		end
	end

	local function build()
		if S.built then return end
		local lp = game:GetService("Players").LocalPlayer
		local parent = lp and lp:FindFirstChildOfClass("PlayerGui")
		pcall(function()
			if gethui then parent = gethui() end
		end)
		if not parent then return end
		S.built = true

		-- 清掉上次运行残留
		pcall(function()
			local old = parent:FindFirstChild("ZamlbloxScopeFx")
			if old then old:Destroy() end
		end)

		S.gui = mk("ScreenGui", {
			Name = "ZamlbloxScopeFx",
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
			DisplayOrder = 5,
		}, parent)

		local ok, group = pcall(function()
			return mk("CanvasGroup", {
				Name = "Group",
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				GroupTransparency = 1,
				Visible = false,
			}, S.gui)
		end)

		if not ok or not group then
			S.flat = true
			group = mk("Frame", {
				Name = "Group",
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Visible = false,
			}, S.gui)
		end
		S.group = group

		for _, key in ipairs({ "top", "bottom", "left", "right" }) do
			S.blocks[key] = mk("Frame", {
				BackgroundColor3 = CFG.color,
				BorderSizePixel = 0,
				ZIndex = CFG.z,
			}, S.group)
		end

		if CFG.showCross then
			for i = 1, 4 do
				S.cross[i] = mk("Frame", {
					BackgroundColor3 = CFG.crossColor,
					BorderSizePixel = 0,
					ZIndex = CFG.z + 1,
				}, S.group)
			end
		end

		if CFG.dot then
			S.dot = mk("Frame", {
				BackgroundColor3 = CFG.dotColor,
				BorderSizePixel = 0,
				ZIndex = CFG.z + 2,
			}, S.group)
			mk("UICorner", { CornerRadius = UDim.new(1, 0) }, S.dot)
		end

		relayout()

		pcall(function()
			local cam = workspace.CurrentCamera
			if cam then
				cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
					if S.scoped then relayout() end
				end)
			end
		end)
	end

	local function setGroupAlpha(a, dur, hide)
		if not S.group then return end
		if S.flat then
			S.group.Visible = a < 1
			return
		end
		local tw = TweenService:Create(S.group,
			TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ GroupTransparency = a })
		tw:Play()
		if hide then
			tw.Completed:Connect(function()
				if not S.scoped and S.group then S.group.Visible = false end
			end)
		end
	end

	function ScopeEffect.SetScoped(on)
		on = on and true or false
		if S.scoped == on then return end
		build()
		if not S.group then return end
		S.scoped = on
		if on then
			relayout()
			S.group.Visible = true
			setGroupAlpha(0, CFG.fadeTime, false)
		else
			setGroupAlpha(1, CFG.fadeTime, true)
		end
	end

	function ScopeEffect.IsScoped()
		return S.scoped
	end

	function ScopeEffect.SetConfig(t)
		for k, v in pairs(t or {}) do
			if CFG[k] ~= nil then CFG[k] = v end
		end
		if S.scoped then relayout() end
	end

	function ScopeEffect.Cleanup()
		if S.gui then
			pcall(function() S.gui:Destroy() end)
		end
		S.gui = nil
		S.group = nil
		S.built = false
		S.scoped = false
		S.strips = {}
	end

	_G.ScopeEffect = ScopeEffect
end
end

-- >>>>>>>>>>>>>>>>>> ActiveFeaturesOverlay.lua
do
--[[
	ActiveFeaturesOverlay.lua  v3  - 功能状态覆盖显示 (Hotkeys Overlay)

	严格对应需求：
	1. 不显示绑定按键，纯覆盖式展示
	2. 左侧为开关图标 或 数值(圆角方块)
	3. 开启：从左侧轻微偏移处向右滑入，滑入完成时渐显同时结束
	4. 列表按开启顺序排列，先开启的在最上方
	5. 关闭：向左移动相同距离并渐隐，渐隐结束后才从列表移除
	6. 开/关 时长、缓动、距离完全一致；列表高度同步收放，无跳动无闪烁

	结构：
	Container (由 UIListLayout 排序, 高度承载间距) -> Visual (做位移/透明度动画)
	列表 AutomaticSize.Y，容器高度 0 <-> H 平滑过渡，其它项跟随移动，不突跳
]]

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")

local ActiveFeatures = {}

-- ============================================================
-- 配置
-- ============================================================
local CONFIG = {
	position = UDim2.new(0, 24, 0, 300),
	anchorPoint = Vector2.new(0, 0),

	width = 204,
	itemHeight = 30,
	itemSpacing = 4,
	titleHeight = 26,
	titleSpacing = 6,
	leftSlot = 26,
	leftPadding = 4,

	panelColor = Color3.fromRGB(32, 32, 34),
	panelTransparency = 0.18,
	textColor = Color3.fromRGB(245, 245, 245),
	textTransparency = 0,
	titleColor = Color3.fromRGB(198, 152, 255),
	valueColor = Color3.fromRGB(190, 190, 195),
	valueBoxColor = Color3.fromRGB(58, 58, 62),
	toggleOnColor = Color3.fromRGB(198, 152, 255),
	indicatorColor = Color3.fromRGB(255, 255, 255),

	font = Enum.Font.GothamMedium,
	titleFont = Enum.Font.GothamBold,
	textSize = 13,
	titleSize = 13,
	valueSize = 12,

	cornerRadius = 6,
	iconCornerRadius = 5,

	-- 开/关共用同一组动画参数，保证完全对称
	animDuration = 0.22,
	animEasing = Enum.EasingStyle.Quart,
	animDirection = Enum.EasingDirection.Out,
	slideDistance = 30,

	showTitle = true,
	hideWhenEmpty = true,
	zIndex = 900,

	-- 名字前的前缀标签，显示为 [ZB] Force Shot；设为 "" 则不显示
	tag = "ZB",
}

-- ============================================================
-- 状态
-- ============================================================
local gui, root, titleFrame, listFrame, listLayout
local records = {}
local orderCounter = 0
local activeCount = 0
local ready = false

-- 名字前缀：[标签名]名字
local function prefixText(text)
	text = tostring(text or "")
	if CONFIG.tag and CONFIG.tag ~= "" then
		return "[" .. CONFIG.tag .. "] " .. text
	end
	return text
end

-- ============================================================
-- 工具
-- ============================================================
local function ti()
	return TweenInfo.new(CONFIG.animDuration, CONFIG.animEasing, CONFIG.animDirection)
end

local function cancelAll(rec)
	if not rec.tweens then return end
	for _, t in ipairs(rec.tweens) do
		pcall(function() t:Cancel() end)
	end
	rec.tweens = {}
end

local function playAll(tweens)
	for _, t in ipairs(tweens) do t:Play() end
end

local function parentTarget()
	local lp = Players.LocalPlayer
	local tg = lp and lp:FindFirstChildOfClass("PlayerGui")
	pcall(function()
		if gethui then tg = gethui() end
	end)
	return tg
end

-- ============================================================
-- 构建
-- ============================================================
local function buildGui()
	if ready then return true end

	local parent = parentTarget()
	if not parent then
		return false
	end

	gui = Instance.new("ScreenGui")
	gui.Name = "ZamlbloxActiveFeatures"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 10
	gui.Parent = parent

	-- 清掉上一次运行残留
	pcall(function()
		for _, c in ipairs(parent:GetChildren()) do
			if c ~= gui and c.Name == "ZamlbloxActiveFeatures" then c:Destroy() end
		end
	end)

	root = Instance.new("Frame")
	root.Name = "Root"
	root.AnchorPoint = CONFIG.anchorPoint
	root.Position = CONFIG.position
	root.Size = UDim2.new(0, CONFIG.width, 0, 0)
	root.AutomaticSize = Enum.AutomaticSize.Y
	root.BackgroundTransparency = 1
	root.BorderSizePixel = 0
	root.ZIndex = CONFIG.zIndex
	root.Visible = false
	root.Parent = gui

	-- 标题
	titleFrame = Instance.new("Frame")
	titleFrame.Name = "Title"
	titleFrame.Size = UDim2.new(1, 0, 0, CONFIG.titleHeight)
	titleFrame.Position = UDim2.new(0, 0, 0, 0)
	titleFrame.BackgroundColor3 = CONFIG.panelColor
	titleFrame.BackgroundTransparency = CONFIG.panelTransparency
	titleFrame.BorderSizePixel = 0
	titleFrame.ZIndex = CONFIG.zIndex + 1
	titleFrame.Visible = CONFIG.showTitle
	titleFrame.Parent = root

	Instance.new("UICorner", titleFrame).CornerRadius = UDim.new(0, CONFIG.cornerRadius)

	local icon = Instance.new("TextLabel")
	icon.Name = "Icon"
	icon.Size = UDim2.new(0, 24, 1, 0)
	icon.Position = UDim2.new(0, 8, 0, -1)
	icon.BackgroundTransparency = 1
	icon.Text = "≡"
	icon.TextColor3 = CONFIG.titleColor
	icon.Font = CONFIG.titleFont
	icon.TextSize = 16
	icon.TextXAlignment = Enum.TextXAlignment.Center
	icon.ZIndex = CONFIG.zIndex + 2
	icon.Parent = titleFrame

	local tText = Instance.new("TextLabel")
	tText.Name = "Text"
	tText.Size = UDim2.new(1, -40, 1, 0)
	tText.Position = UDim2.new(0, 34, 0, 0)
	tText.BackgroundTransparency = 1
	tText.Text = "Hotkeys"
	tText.TextColor3 = CONFIG.titleColor
	tText.Font = CONFIG.titleFont
	tText.TextSize = CONFIG.titleSize
	tText.TextXAlignment = Enum.TextXAlignment.Left
	tText.ZIndex = CONFIG.zIndex + 2
	tText.Parent = titleFrame

	-- 列表
	listFrame = Instance.new("Frame")
	listFrame.Name = "List"
	listFrame.BackgroundTransparency = 1
	listFrame.BorderSizePixel = 0
	listFrame.Position = UDim2.new(0, 0, 0, CONFIG.titleHeight + CONFIG.titleSpacing)
	listFrame.Size = UDim2.new(1, 0, 0, 0)
	listFrame.AutomaticSize = Enum.AutomaticSize.Y
	listFrame.ZIndex = CONFIG.zIndex + 1
	listFrame.Parent = root

	listLayout = Instance.new("UIListLayout")
	listLayout.FillDirection = Enum.FillDirection.Vertical
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Padding = UDim.new(0, 0) -- 间距并入容器高度，收起时一起消掉
	listLayout.Parent = listFrame

	ready = true
	return true
end

-- 创建一条功能项
local function createRecord(name, value, kind, displayName)
	local container = Instance.new("Frame")
	container.Name = "Item_" .. name
	container.BackgroundTransparency = 1
	container.BorderSizePixel = 0
	container.Size = UDim2.new(1, 0, 0, 0)
	container.ClipsDescendants = false
	container.ZIndex = CONFIG.zIndex + 1

	orderCounter = orderCounter + 1
	container.LayoutOrder = orderCounter
	container.Parent = listFrame

	local visual = Instance.new("Frame")
	visual.Name = "Visual"
	visual.Size = UDim2.new(1, 0, 0, CONFIG.itemHeight)
	visual.Position = UDim2.new(0, -CONFIG.slideDistance, 0, 0)
	visual.BackgroundColor3 = CONFIG.panelColor
	visual.BackgroundTransparency = 1
	visual.BorderSizePixel = 0
	visual.ZIndex = CONFIG.zIndex + 2
	visual.Parent = container

	Instance.new("UICorner", visual).CornerRadius = UDim.new(0, CONFIG.cornerRadius)

	local rec = {
		name = name,
		kind = kind,
		value = value,
		displayName = displayName or name,
		container = container,
		visual = visual,
		state = "opening",
		tweens = {},
	}

	if kind == "value" then
		local box = Instance.new("Frame")
		box.Name = "ValueBox"
		box.Size = UDim2.new(0, CONFIG.leftSlot - 2, 0, CONFIG.leftSlot - 2)
		box.Position = UDim2.new(0, CONFIG.leftPadding + 1, 0.5, -(CONFIG.leftSlot - 2) / 2)
		box.BackgroundColor3 = CONFIG.valueBoxColor
		box.BackgroundTransparency = 1
		box.BorderSizePixel = 0
		box.ZIndex = CONFIG.zIndex + 3
		box.Parent = visual

		Instance.new("UICorner", box).CornerRadius = UDim.new(0, CONFIG.iconCornerRadius)

		local vt = Instance.new("TextLabel")
		vt.Name = "Value"
		vt.Size = UDim2.new(1, 0, 1, 0)
		vt.BackgroundTransparency = 1
		vt.Text = tostring(value)
		vt.TextColor3 = CONFIG.valueColor
		vt.Font = CONFIG.font
		vt.TextSize = CONFIG.valueSize
		vt.TextTransparency = 1
		vt.ZIndex = CONFIG.zIndex + 4
		vt.Parent = box

		rec.valueBox = box
		rec.valueText = vt
	else
		local ib = Instance.new("Frame")
		ib.Name = "Toggle"
		ib.Size = UDim2.new(0, CONFIG.leftSlot - 2, 0, CONFIG.leftSlot - 2)
		ib.Position = UDim2.new(0, CONFIG.leftPadding + 1, 0.5, -(CONFIG.leftSlot - 2) / 2)
		ib.BackgroundColor3 = CONFIG.toggleOnColor
		ib.BackgroundTransparency = 1
		ib.BorderSizePixel = 0
		ib.ZIndex = CONFIG.zIndex + 3
		ib.Parent = visual

		Instance.new("UICorner", ib).CornerRadius = UDim.new(0, CONFIG.iconCornerRadius)

		local ind = Instance.new("Frame")
		ind.Name = "Indicator"
		ind.Size = UDim2.new(0, 9, 0, 4)
		ind.Position = UDim2.new(0.5, -4.5, 0.5, -2)
		ind.BackgroundColor3 = CONFIG.indicatorColor
		ind.BackgroundTransparency = 1
		ind.BorderSizePixel = 0
		ind.ZIndex = CONFIG.zIndex + 4
		ind.Parent = ib

		Instance.new("UICorner", ind).CornerRadius = UDim.new(0, 2)

		rec.iconBg = ib
		rec.indicator = ind
	end

	local label = Instance.new("TextLabel")
	label.Name = "Label"
	label.Size = UDim2.new(1, -(CONFIG.leftSlot + CONFIG.leftPadding + 8), 1, 0)
	label.Position = UDim2.new(0, CONFIG.leftSlot + CONFIG.leftPadding + 4, 0, 0)
	label.BackgroundTransparency = 1
	label.Text = prefixText(displayName or name)
	label.TextColor3 = CONFIG.textColor
	label.Font = CONFIG.font
	label.TextSize = CONFIG.textSize
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextTruncate = Enum.TextTruncate.AtEnd
	label.TextTransparency = 1
	label.ZIndex = CONFIG.zIndex + 4
	label.Parent = visual

	rec.text = label
	return rec
end

-- ============================================================
-- 动画 (开/关 参数完全一致)
-- ============================================================
local function animateOpen(rec)
	cancelAll(rec)
	rec.state = "opening"

	local info = ti()
	local targetH = CONFIG.itemHeight + CONFIG.itemSpacing
	local t = {}

	t[#t + 1] = TweenService:Create(rec.container, info, {
		Size = UDim2.new(1, 0, 0, targetH),
	})
	t[#t + 1] = TweenService:Create(rec.visual, info, {
		Position = UDim2.new(0, 0, 0, 0),
		BackgroundTransparency = CONFIG.panelTransparency,
	})
	t[#t + 1] = TweenService:Create(rec.text, info, {
		TextTransparency = CONFIG.textTransparency,
	})

	if rec.iconBg then
		t[#t + 1] = TweenService:Create(rec.iconBg, info, { BackgroundTransparency = 0.15 })
		t[#t + 1] = TweenService:Create(rec.indicator, info, { BackgroundTransparency = 0.15 })
	end
	if rec.valueBox then
		t[#t + 1] = TweenService:Create(rec.valueBox, info, { BackgroundTransparency = 0.3 })
		t[#t + 1] = TweenService:Create(rec.valueText, info, { TextTransparency = 0 })
	end

	rec.tweens = t
	playAll(t)

	local owner = t[1]
	owner.Completed:Connect(function(state)
		if rec.state == "opening" and state == Enum.PlaybackState.Completed then
			rec.state = "open"
		end
	end)
end

local function animateClose(rec, onDone)
	cancelAll(rec)
	rec.state = "closing"

	local info = ti()
	local t = {}

	t[#t + 1] = TweenService:Create(rec.container, info, {
		Size = UDim2.new(1, 0, 0, 0),
	})
	t[#t + 1] = TweenService:Create(rec.visual, info, {
		Position = UDim2.new(0, -CONFIG.slideDistance, 0, 0),
		BackgroundTransparency = 1,
	})
	t[#t + 1] = TweenService:Create(rec.text, info, { TextTransparency = 1 })

	if rec.iconBg then
		t[#t + 1] = TweenService:Create(rec.iconBg, info, { BackgroundTransparency = 1 })
		t[#t + 1] = TweenService:Create(rec.indicator, info, { BackgroundTransparency = 1 })
	end
	if rec.valueBox then
		t[#t + 1] = TweenService:Create(rec.valueBox, info, { BackgroundTransparency = 1 })
		t[#t + 1] = TweenService:Create(rec.valueText, info, { TextTransparency = 1 })
	end

	rec.tweens = t
	playAll(t)

	local owner = t[1]
	owner.Completed:Connect(function(state)
		if rec.state ~= "closing" then return end
		if state ~= Enum.PlaybackState.Completed then return end
		-- 位移 + 渐隐 + 高度收起 同时结束，之后才真正移除
		if rec.container then rec.container:Destroy() end
		if onDone then onDone() end
	end)
end

-- 标题淡入/淡出 (同参数)
local function fadeTitle(show)
	if not titleFrame or not CONFIG.showTitle then return end
	local bg = show and CONFIG.panelTransparency or 1
	local tx = show and 0 or 1
	TweenService:Create(titleFrame, ti(), { BackgroundTransparency = bg }):Play()
	for _, child in ipairs(titleFrame:GetChildren()) do
		if child:IsA("TextLabel") then
			TweenService:Create(child, ti(), { TextTransparency = tx }):Play()
		end
	end
end

-- ============================================================
-- API
-- ============================================================
function ActiveFeatures.Enable(name, value, kind, displayName)
	kind = kind or "toggle"
	if not buildGui() then return nil end

	local existing = records[name]
	if existing then
		if existing.state ~= "closing" then
			-- 已在列表中：更新数值即可，不重排、不闪动
			existing.value = value
			if kind == "value" and existing.valueText then
				existing.valueText.Text = tostring(value)
			end
			if displayName and existing.text then
				existing.displayName = displayName
				existing.text.Text = prefixText(displayName)
			end
			return existing
		end
		-- 关闭动画尚未结束就再次开启：反向恢复，不新建、不重复
		activeCount = activeCount + 1
		root.Visible = true
		fadeTitle(true)
		animateOpen(existing)
		return existing
	end

	if activeCount == 0 then
		root.Visible = true
		fadeTitle(true)
	end

	local rec = createRecord(name, value, kind, displayName)
	records[name] = rec
	activeCount = activeCount + 1
	animateOpen(rec)
	return rec
end

function ActiveFeatures.Disable(name, immediate)
	local rec = records[name]
	if not rec then return end
	if rec.state == "closing" and not immediate then return end

	activeCount = math.max(0, activeCount - 1)

	if immediate then
		cancelAll(rec)
		if rec.container then rec.container:Destroy() end
		if records[name] == rec then records[name] = nil end
		if activeCount == 0 then
			fadeTitle(false)
			if CONFIG.hideWhenEmpty then root.Visible = false end
		end
		return
	end

	if activeCount == 0 then
		fadeTitle(false)
	end

	animateClose(rec, function()
		-- 渐隐/位移/收起 全部结束后才从列表移除
		if records[name] == rec then records[name] = nil end
		if activeCount <= 0 and CONFIG.hideWhenEmpty then
			root.Visible = false
		end
	end)
end

function ActiveFeatures.Toggle(name, value, kind)
	if ActiveFeatures.IsEnabled(name) then
		ActiveFeatures.Disable(name)
		return false
	end
	ActiveFeatures.Enable(name, value, kind)
	return true
end

function ActiveFeatures.IsEnabled(name)
	local rec = records[name]
	return rec ~= nil and rec.state ~= "closing"
end

function ActiveFeatures.UpdateValue(name, value)
	local rec = records[name]
	if not rec then return end
	rec.value = value
	if rec.valueText then
		rec.valueText.Text = tostring(value)
	end
end

-- 取内部记录（桥接层用来改显示名等）
function ActiveFeatures.GetRecord(name)
	return records[name]
end

-- 修改显示名（内部 id 不变）
function ActiveFeatures.SetDisplayName(name, displayName)
	local rec = records[name]
	if rec and rec.text and displayName and displayName ~= "" then
		rec.displayName = displayName
		rec.text.Text = prefixText(displayName)
	end
end

-- 前缀标签：[标签名]名字；传 "" 或 nil 则取消前缀
function ActiveFeatures.SetTag(tag)
	CONFIG.tag = tag or ""
	for _, rec in pairs(records) do
		if rec.text then
			rec.text.Text = prefixText(rec.displayName or rec.name)
		end
	end
	return ActiveFeatures
end

function ActiveFeatures.GetTag()
	return CONFIG.tag
end

-- 给外部拼提示文案用（如灵动岛通知）
function ActiveFeatures.Prefix(text)
	return prefixText(text)
end

function ActiveFeatures.Clear(immediate)
	local snapshot = records
	records = {}
	activeCount = 0

	for _, rec in pairs(snapshot) do
		cancelAll(rec)
		if rec.container then
			if immediate then
				rec.container:Destroy()
			else
				rec.state = "closing"
				animateClose(rec, function() end)
			end
		end
	end

	fadeTitle(false)
	if root then
		if immediate then
			root.Visible = false
		else
			task.delay(CONFIG.animDuration + 0.03, function()
				if activeCount == 0 and root then
					root.Visible = false
				end
			end)
		end
	end
end

function ActiveFeatures.SetConfig(tbl)
	for k, v in pairs(tbl) do
		if CONFIG[k] ~= nil then CONFIG[k] = v end
	end
	if root then
		root.Position = CONFIG.position
		root.AnchorPoint = CONFIG.anchorPoint
		root.Size = UDim2.new(0, CONFIG.width, 0, root.Size.Y.Offset)
	end
	if titleFrame then titleFrame.Visible = CONFIG.showTitle end
end

function ActiveFeatures.Cleanup()
	ActiveFeatures.Clear(true)
	if gui then
		gui:Destroy()
		gui = nil
	end
	ready = false
	records = {}
	orderCounter = 0
	activeCount = 0
end

-- 预设
ActiveFeatures.Presets = {
	dt = {
		titleColor = Color3.fromRGB(198, 152, 255),
		toggleOnColor = Color3.fromRGB(198, 152, 255),
	},
	csgo = {
		titleColor = Color3.fromRGB(255, 190, 70),
		toggleOnColor = Color3.fromRGB(255, 190, 70),
	},
	mono = {
		titleColor = Color3.fromRGB(235, 235, 235),
		toggleOnColor = Color3.fromRGB(235, 235, 235),
		valueColor = Color3.fromRGB(210, 210, 210),
	},
}

function ActiveFeatures.UsePreset(name)
	local p = ActiveFeatures.Presets[name]
	if p then ActiveFeatures.SetConfig(p) return true end
	return false
end

_G.ActiveFeatures = ActiveFeatures
end

-- >>>>>>>>>>>>>>>>>> DynamicIsland.lua
do
--[[
	DynamicIsland.lua - 灵动岛式状态栏 (neverlose 风格)

	还原内容：NL 标志 / 信号条 + FPS / 时钟 + 时间 / 显示器 + GPU /
	          徽章 + KD / 信号条 + PING

	特点：
	- 胶囊形，宽度随内容平滑伸缩（真·灵动岛手感）
	- 数值定宽防抖动，不会因为 176→60 而左右抽
	- 位置可切换：上面居中 / 下面居中 / 右上 / 左上（另有左下、右下）
	- 支持通知：短暂展开显示一条消息再收回
	- 定位用绝对偏移而非 AnchorPoint，移动过程是平滑 tween，不会瞬移

	用法：
		local Island = dofile("DynamicIsland.lua")
		Island.Init({ position = "BottomCenter" })
		Island.SetPosition("TopCenter")     -- 上中 / 下中 / 右上 / 左上
		Island.Notify("Silent Aim 已开启", 2)
		Island.SetItemEnabled("gpu", false) -- 隐藏某一段
		Island.Destroy()
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Stats = game:GetService("Stats")
local TextService = game:GetService("TextService")

local Island = {}

-- ============================================================
-- 配置
-- ============================================================
local CFG = {
	position = "BottomCenter",

	height = 28,
	paddingX = 12,          -- 左右内边距
	gap = 10,               -- 段间距
	margin = 18,            -- 距屏幕边缘

	bgColor = Color3.fromRGB(14, 14, 16),
	bgTransparency = 0.10,
	strokeColor = Color3.fromRGB(255, 255, 255),
	strokeTransparency = 0.93,

	textColor = Color3.fromRGB(236, 236, 236),
	subColor = Color3.fromRGB(198, 198, 200),
	accentColor = Color3.fromRGB(150, 200, 255),   -- NL 标志
	iconColor = Color3.fromRGB(225, 225, 228),

	font = Enum.Font.GothamBold,
	textSize = 13,

	animDuration = 0.34,
	animEasing = Enum.EasingStyle.Quint,
	animDirection = Enum.EasingDirection.Out,

	items = { "logo", "fps", "time", "gpu", "kd", "ping" },

	-- 数据刷新
	fpsInterval = 0.25,
	statInterval = 0.6,
	slowInterval = 1.0,
}

-- 位置名映射（中英文都可用；中文键必须加引号，Lua 标识符不支持非 ASCII）
local POSITIONS = {
	["TopCenter"] = "TopCenter",    ["上中"] = "TopCenter",    ["上居中"] = "TopCenter",
	["BottomCenter"] = "BottomCenter", ["下中"] = "BottomCenter", ["下居中"] = "BottomCenter",
	["TopRight"] = "TopRight",      ["右上"] = "TopRight",
	["TopLeft"] = "TopLeft",        ["左上"] = "TopLeft",
	["BottomRight"] = "BottomRight", ["右下"] = "BottomRight",
	["BottomLeft"] = "BottomLeft",  ["左下"] = "BottomLeft",
}

-- 每一段的固定宽度（定宽 = 数值变化不抽动）
local SEG_WIDTH = {
	logo = 24,
	fps = 80,
	time = 62,
	gpu = 82,
	kd = 66,
	ping = 66,
}

-- ============================================================
-- 状态
-- ============================================================
local S = {
	gui = nil,
	holder = nil,
	pill = nil,
	pillCorner = nil,
	itemsRow = nil,
	notifRow = nil,
	labels = {},
	segs = {},
	conns = {},
	enabled = {},
	order = {},
	fps = 0,
	fpsSmooth = 60,
	cpu = 0,
	gpu = 0,
	ping = 0,
	kd = 0,
	notifToken = 0,
	ready = false,
	providers = {},
}

-- ============================================================
-- 小工具
-- ============================================================
local function new(class, props, parent)
	local inst = Instance.new(class)
	for k, v in pairs(props or {}) do
		inst[k] = v
	end
	if parent then inst.Parent = parent end
	return inst
end

local function track(conn)
	S.conns[#S.conns + 1] = conn
	return conn
end

-- ============================================================
-- 图标（用 Frame 拼，避免字体缺字形）
-- ============================================================
local function iconBars(parent, color, count)
	local w = count * 3 - 1
	local root = new("Frame", {
		Size = UDim2.new(0, w, 0, 9),
		BackgroundTransparency = 1,
	}, parent)

	for i = 1, count do
		local h = 3 + math.floor((i - 1) * 6 / math.max(1, count - 1))
		new("Frame", {
			Size = UDim2.new(0, 2, 0, h),
			Position = UDim2.new(0, (i - 1) * 3, 1, -h),
			BackgroundColor3 = color,
			BackgroundTransparency = 0,
			BorderSizePixel = 0,
		}, root)
	end
	return root
end

local function iconClock(parent, color)
	local root = new("Frame", {
		Size = UDim2.new(0, 10, 0, 10),
		BackgroundTransparency = 1,
	}, parent)

	local ring = new("Frame", {
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
	}, root)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, ring)
	new("UIStroke", {
		Color = color,
		Thickness = 1.3,
		Transparency = 0,
	}, ring)

	-- 时针
	new("Frame", {
		Size = UDim2.new(0, 1.3, 0, 3.6),
		Position = UDim2.new(0.5, -0.65, 0.5, -3.2),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, ring)
	-- 分针
	new("Frame", {
		Size = UDim2.new(0, 3.0, 0, 1.3),
		Position = UDim2.new(0.5, -0.2, 0.5, -0.65),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, ring)
	return root
end

local function iconChip(parent, color)
	local root = new("Frame", {
		Size = UDim2.new(0, 10, 0, 10),
		BackgroundTransparency = 1,
	}, parent)

	local box = new("Frame", {
		Size = UDim2.new(0, 7.5, 0, 7.5),
		Position = UDim2.new(0.5, -3.75, 0.5, -3.75),
		BackgroundTransparency = 1,
	}, root)
	new("UICorner", { CornerRadius = UDim.new(0, 2) }, box)
	new("UIStroke", { Color = color, Thickness = 1.3 }, box)

	new("Frame", {
		Size = UDim2.new(0, 3, 0, 3),
		Position = UDim2.new(0.5, -1.5, 0.5, -1.5),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, root)

	-- 四个引脚
	for _, p in ipairs({
		{ UDim2.new(0.5, -0.9, 0, 0), UDim2.new(0, 1.8, 0, 2) },
		{ UDim2.new(0.5, -0.9, 1, -2), UDim2.new(0, 1.8, 0, 2) },
		{ UDim2.new(0, 0, 0.5, -0.9), UDim2.new(0, 2, 0, 1.8) },
		{ UDim2.new(1, -2, 0.5, -0.9), UDim2.new(0, 2, 0, 1.8) },
	}) do
		new("Frame", {
			Size = p[2],
			Position = p[1],
			BackgroundColor3 = color,
			BorderSizePixel = 0,
		}, root)
	end
	return root
end

local function iconMonitor(parent, color)
	local root = new("Frame", {
		Size = UDim2.new(0, 11, 0, 10),
		BackgroundTransparency = 1,
	}, parent)

	local screen = new("Frame", {
		Size = UDim2.new(0, 10, 0, 6.5),
		Position = UDim2.new(0, 0.5, 0, 0),
		BackgroundTransparency = 1,
	}, root)
	new("UICorner", { CornerRadius = UDim.new(0, 2) }, screen)
	new("UIStroke", { Color = color, Thickness = 1.3 }, screen)

	new("Frame", {
		Size = UDim2.new(0, 1.4, 0, 1.6),
		Position = UDim2.new(0.5, -0.7, 0, 6.5),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, root)

	new("Frame", {
		Size = UDim2.new(0, 5, 0, 1.4),
		Position = UDim2.new(0.5, -2.5, 0, 8.1),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, root)
	return root
end

local function iconBadge(parent, color)
	local root = new("Frame", {
		Size = UDim2.new(0, 10, 0, 10),
		BackgroundTransparency = 1,
	}, parent)

	local ring = new("Frame", {
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
	}, root)
	new("UICorner", { CornerRadius = UDim.new(1, 0) }, ring)
	new("UIStroke", { Color = color, Thickness = 1.3 }, ring)

	new("Frame", {
		Size = UDim2.new(0, 3, 0, 3),
		Position = UDim2.new(0.5, -1.5, 0.5, -1.5),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
	}, root)
	return root
end

local function iconLogo(parent, color)
	local lbl = new("TextLabel", {
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
		Text = "NL",
		TextColor3 = color,
		Font = Enum.Font.GothamBlack,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, parent)
	return lbl
end

-- ============================================================
-- 段构建
-- ============================================================
local function buildSegment(key)
	local width = SEG_WIDTH[key] or 60

	local seg = new("Frame", {
		Name = "Seg_" .. key,
		Size = UDim2.new(0, width, 1, 0),
		BackgroundTransparency = 1,
		LayoutOrder = #S.order + 1,
	}, S.itemsRow)

	local label
	if key == "logo" then
		iconLogo(seg, CFG.accentColor)
		S.segs[key] = seg
		return seg
	end

	-- 图标
	local iconWrap = new("Frame", {
		Size = UDim2.new(0, 12, 1, 0),
		BackgroundTransparency = 1,
	}, seg)
	local iconHolder = new("Frame", {
		Size = UDim2.new(0, 12, 0, 10),
		Position = UDim2.new(0, 0, 0.5, -5),
		BackgroundTransparency = 1,
	}, iconWrap)

	local icon
	if key == "fps" or key == "ping" then
		icon = iconBars(iconHolder, CFG.iconColor, key == "fps" and 4 or 3)
	elseif key == "time" then
		icon = iconClock(iconHolder, CFG.iconColor)
	elseif key == "cpu" then
		icon = iconChip(iconHolder, CFG.iconColor)
	elseif key == "gpu" then
		icon = iconMonitor(iconHolder, CFG.iconColor)
	else
		icon = iconBadge(iconHolder, CFG.iconColor)
	end
	if icon then
		icon.AnchorPoint = Vector2.new(0, 0.5)
		icon.Position = UDim2.new(0, 0, 0.5, 0)
	end

	-- 文本
	label = new("TextLabel", {
		Name = "Text",
		Size = UDim2.new(0, width - 16, 1, 0),
		Position = UDim2.new(0, 16, 0, 0),
		BackgroundTransparency = 1,
		Text = "",
		TextColor3 = CFG.textColor,
		Font = CFG.font,
		TextSize = CFG.textSize,
		TextXAlignment = Enum.TextXAlignment.Left,
		RichText = false,
	}, seg)

	S.labels[key] = label
	S.segs[key] = seg
	return seg
end

-- ============================================================
-- 布局
-- ============================================================
local function contentWidth()
	local total = 0
	local count = 0
	for _, key in ipairs(S.order) do
		if S.enabled[key] then
			if count > 0 then total = total + CFG.gap end
			total = total + (SEG_WIDTH[key] or 60)
			count = count + 1
		end
	end
	return total, count
end

local function targetPosition(w, h, screen)
	local pos = S.positionName
	local m = CFG.margin
	if pos == "TopCenter" then
		return UDim2.new(0, (screen.X - w) / 2, 0, m)
	elseif pos == "BottomCenter" then
		return UDim2.new(0, (screen.X - w) / 2, 0, screen.Y - h - m)
	elseif pos == "TopRight" then
		return UDim2.new(0, screen.X - w - m, 0, m)
	elseif pos == "TopLeft" then
		return UDim2.new(0, m, 0, m)
	elseif pos == "BottomRight" then
		return UDim2.new(0, screen.X - w - m, 0, screen.Y - h - m)
	elseif pos == "BottomLeft" then
		return UDim2.new(0, m, 0, screen.Y - h - m)
	end
	return UDim2.new(0, (screen.X - w) / 2, 0, screen.Y - h - m)
end

local function layout(animate)
	if not S.pill then return end

	local cam = workspace.CurrentCamera
	local screen = cam and cam.ViewportSize or Vector2.new(1280, 720)

	local h = S.pillHeight or CFG.height
	local w, count = contentWidth()

	-- 通知态时用通知行宽度
	if S.notifRow and S.notifRow.Visible then
		w = (S.notifWidth or w)
	end

	w = w + CFG.paddingX * 2
	if count == 0 and not (S.notifRow and S.notifRow.Visible) then
		w = 60
	end

	local targetSize = UDim2.new(0, w, 0, h)
	local targetPos = targetPosition(w, h, screen)

	if animate == false then
		S.pill.Size = targetSize
		S.pill.Position = targetPos
		if S.pillCorner then
			S.pillCorner.CornerRadius = UDim.new(0, h / 2)
		end
	else
		local info = TweenInfo.new(CFG.animDuration, CFG.animEasing, CFG.animDirection)
		TweenService:Create(S.pill, info, {
			Size = targetSize,
			Position = targetPos,
		}):Play()
		if S.pillCorner then
			S.pillCorner.CornerRadius = UDim.new(0, h / 2)
		end
	end
end

-- ============================================================
-- 数值
-- ============================================================
local function fmtInt(v)
	return tostring(math.floor(v + 0.5))
end

local function readPing()
	local ok, v = pcall(function()
		return Stats.Network.ServerStatsItem["Data Ping"]:GetValue()
	end)
	if ok and type(v) == "number" then
		return v
	end
	return 0
end

local function readKD()
	-- 1) 自定义 provider
	local p = S.providers.kd
	if p then
		local ok, v = pcall(p)
		if ok and type(v) == "number" then return v end
	end

	-- 2) leaderstats
	local lp = Players.LocalPlayer
	local ok, kd = pcall(function()
		local ls = lp:FindFirstChild("leaderstats")
		if not ls then return nil end
		local k = ls:FindFirstChild("Kills") or ls:FindFirstChild("Kill") or ls:FindFirstChild("K")
		local d = ls:FindFirstChild("Deaths") or ls:FindFirstChild("Death") or ls:FindFirstChild("D")
		if not (k and d) then return nil end
		local kv = tonumber(k.Value) or 0
		local dv = tonumber(d.Value) or 0
		return dv > 0 and (kv / dv) or kv
	end)
	if ok and type(kd) == "number" then
		return kd
	end
	return 0
end

local function updateLabels()
	if S.labels.fps then
		S.labels.fps.Text = fmtInt(S.fpsSmooth) .. " FPS"
	end
	if S.labels.time then
		S.labels.time.Text = os.date("%H:%M")
	end
	if S.labels.gpu then
		S.labels.gpu.Text = fmtInt(S.gpu) .. "% GPU"
	end
	if S.labels.kd then
		S.labels.kd.Text = string.format("%.1f KD", S.kd)
	end
	if S.labels.ping then
		S.labels.ping.Text = fmtInt(S.ping) .. " MS"
	end
end

-- ============================================================
-- 构建
-- ============================================================
local function build()
	if S.ready then return end

	local lp = Players.LocalPlayer
	local parent = lp and lp:FindFirstChildOfClass("PlayerGui")
	pcall(function()
		if gethui then parent = gethui() end
	end)
	if not parent then return end
	S.ready = true

	-- 清掉上一次运行残留
	pcall(function()
		local old = parent:FindFirstChild("ZamlbloxDynamicIsland")
		if old then old:Destroy() end
	end)

	S.gui = new("ScreenGui", {
		Name = "ZamlbloxDynamicIsland",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 20,
	}, parent)

	S.holder = new("Frame", {
		Name = "Holder",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
		Active = false,
	}, S.gui)

	S.pill = new("Frame", {
		Name = "Pill",
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.new(0, 0, 0, 0),
		Size = UDim2.new(0, 120, 0, CFG.height),
		BackgroundColor3 = CFG.bgColor,
		BackgroundTransparency = CFG.bgTransparency,
		BorderSizePixel = 0,
		Active = false,
	}, S.holder)

	S.pillCorner = new("UICorner", { CornerRadius = UDim.new(0, CFG.height / 2) }, S.pill)
	new("UIStroke", {
		Color = CFG.strokeColor,
		Transparency = CFG.strokeTransparency,
		Thickness = 1,
	}, S.pill)

	-- 内容行（正常态）
	S.itemsRow = new("Frame", {
		Name = "Items",
		Size = UDim2.new(0, 0, 1, 0),
		Position = UDim2.new(0, CFG.paddingX, 0, 0),
		BackgroundTransparency = 1,
		ClipsDescendants = false,
	}, S.pill)

	new("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, CFG.gap),
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, S.itemsRow)

	-- 通知行
	S.notifRow = new("Frame", {
		Name = "Notif",
		Size = UDim2.new(0, 0, 1, 0),
		Position = UDim2.new(0, CFG.paddingX, 0, 0),
		BackgroundTransparency = 1,
		Visible = false,
	}, S.pill)

	new("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, CFG.gap),
		VerticalAlignment = Enum.VerticalAlignment.Center,
	}, S.notifRow)

	-- 生成各段
	for _, key in ipairs(CFG.items) do
		S.enabled[key] = true
		S.order[#S.order + 1] = key
		buildSegment(key)
	end

	S.positionName = POSITIONS[CFG.position] or "BottomCenter"

	updateLabels()
	layout(false)

	-- 视口变化
	local cam = workspace.CurrentCamera
	if cam then
		track(cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			layout(false)
		end))
	end
end

-- ============================================================
-- 循环
-- ============================================================
local acc = { fps = 0, stat = 0, slow = 0, frames = 0 }

local function startLoop()
	if S.loopStarted then return end
	S.loopStarted = true
	track(RunService.RenderStepped:Connect(function(dt)
		if not S.pill then return end
		if dt > 0 then
			S.fps = 1 / dt
			S.fpsSmooth = S.fpsSmooth + (S.fps - S.fpsSmooth) * math.min(1, dt * 6)
		end

		acc.fps = acc.fps + dt
		acc.stat = acc.stat + dt
		acc.slow = acc.slow + dt

		if acc.fps >= CFG.fpsInterval then
			acc.fps = 0
			if S.labels.fps then
				S.labels.fps.Text = fmtInt(S.fpsSmooth) .. " FPS"
			end
		end

		if acc.stat >= CFG.statInterval then
			acc.stat = 0
			-- Roblox 读不到真实 GPU 占用，用帧率负载估算（可自行替换）
			local load = math.clamp((1 - S.fpsSmooth / 144) * 100, 0, 100)
			S.gpu = S.gpu + ((14 + load * 0.62) - S.gpu) * 0.35
			S.ping = readPing()

			if S.labels.gpu then S.labels.gpu.Text = fmtInt(S.gpu) .. "% GPU" end
			if S.labels.ping then S.labels.ping.Text = fmtInt(S.ping) .. " MS" end
		end

		if acc.slow >= CFG.slowInterval then
			acc.slow = 0
			if S.labels.time then
				S.labels.time.Text = os.date("%H:%M")
			end
			S.kd = readKD()
			if S.labels.kd then
				S.labels.kd.Text = string.format("%.1f KD", S.kd)
			end
		end
	end))
end

-- ============================================================
-- API
-- ============================================================
function Island.Init(cfg)
	for k, v in pairs(cfg or {}) do
		if CFG[k] ~= nil then CFG[k] = v end
	end
	S.pillHeight = CFG.height
	build()
	startLoop()
	return Island
end

function Island.SetPosition(name)
	build()
	local key = POSITIONS[name] or POSITIONS[tostring(name)] or "BottomCenter"
	S.positionName = key
	layout(true)
	return Island
end

function Island.GetPosition()
	return S.positionName
end

function Island.SetItemEnabled(itemKey, enabled)
	build()
	if S.segs[itemKey] == nil then return Island end
	S.enabled[itemKey] = enabled and true or false
	S.segs[itemKey].Visible = S.enabled[itemKey]
	layout(true)
	return Island
end

function Island.SetItems(list)
	build()
	for _, key in ipairs(S.order) do
		S.enabled[key] = false
		if S.segs[key] then S.segs[key].Visible = false end
	end
	for _, key in ipairs(list) do
		if S.segs[key] then
			S.enabled[key] = true
			S.segs[key].Visible = true
			S.segs[key].LayoutOrder = table.find(list, key) or 1
		end
	end
	layout(true)
	return Island
end

function Island.SetProvider(itemKey, fn)
	S.providers[itemKey] = fn
	if itemKey == "kd" then S.kd = readKD() end
	updateLabels()
	return Island
end

-- 灵动岛式通知：展开显示一条，再收回
function Island.Notify(text, duration, iconKey)
	build()
	if not S.notifRow then return Island end
	duration = duration or 2.2
	S.notifToken = S.notifToken + 1
	local token = S.notifToken

	-- 清空旧内容
	for _, c in ipairs(S.notifRow:GetChildren()) do
		if c:IsA("Frame") then c:Destroy() end
	end

	local textSize = TextService:GetTextSize(
		text or "",
		CFG.textSize,
		CFG.font,
		Vector2.new(1000, 40)
	)

	local iconW = 12
	local w = iconW + 6 + textSize.X

	local seg = new("Frame", {
		Size = UDim2.new(0, w, 1, 0),
		BackgroundTransparency = 1,
	}, S.notifRow)

	local ih = new("Frame", {
		Size = UDim2.new(0, 12, 0, 10),
		Position = UDim2.new(0, 0, 0.5, -5),
		BackgroundTransparency = 1,
	}, seg)

	if iconKey == "logo" then
		local l = iconLogo(ih, CFG.accentColor)
		l.TextSize = 13
	else
		local ic = iconBadge(ih, CFG.accentColor)
		ic.Position = UDim2.new(0, 0, 0.5, -5)
	end

	new("TextLabel", {
		Size = UDim2.new(0, textSize.X + 2, 1, 0),
		Position = UDim2.new(0, iconW + 6, 0, 0),
		BackgroundTransparency = 1,
		Text = text or "",
		TextColor3 = CFG.textColor,
		Font = CFG.font,
		TextSize = CFG.textSize,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, seg)

	-- 展开
	local oldH = CFG.height      -- 基础高度，连发通知时不会被叠高
	local newH = CFG.height + 8
	S.pillHeight = newH

	S.itemsRow.Visible = false
	S.notifRow.Visible = true
	S.notifWidth = w

	S.pillCorner.CornerRadius = UDim.new(0, newH / 2)
	layout(true)

	task.delay(duration, function()
		if S.notifToken ~= token then return end
		-- 收回
		S.notifRow.Visible = false
		S.itemsRow.Visible = true
		S.pillHeight = oldH
		layout(true)
		S.pillCorner.CornerRadius = UDim.new(0, oldH / 2)
	end)

	return Island
end

function Island.SetVisible(v)
	build()
	if S.gui then S.gui.Enabled = v and true or false end
	return Island
end

function Island.SetConfig(tbl)
	for k, v in pairs(tbl or {}) do
		if CFG[k] ~= nil then CFG[k] = v end
	end
	if S.pill then
		S.pill.BackgroundColor3 = CFG.bgColor
		S.pill.BackgroundTransparency = CFG.bgTransparency
		layout(false)
	end
	return Island
end

function Island.Destroy()
	for _, c in ipairs(S.conns) do
		pcall(function() c:Disconnect() end)
	end
	S.conns = {}
	if S.gui then
		S.gui:Destroy()
		S.gui = nil
	end
	S.ready = false
	S.loopStarted = false
	S.pill = nil
end

_G.DynamicIsland = Island
end

-- >>>>>>>>>>>>>>>>>> 初始化

do
	task.spawn(function()
		-- 延后启动，避开主脚本启动阶段的 UI 清场逻辑
		task.wait(0.4)

		pcall(function()
			_G.DynamicIsland.Init({
				position = "BottomCenter",
				items = { "logo", "fps", "time", "gpu", "kd", "ping" },
			})
		end)

		-- 应用名字前缀标签（[标签名] 功能名）
		pcall(function()
			if _G.ZB and _G.ZB.tag ~= nil then
				_G.ActiveFeatures.SetTag(_G.ZB.tag)
			end
		end)

		-- 功能开关兜底同步：按键、菜单、功能页三条路径都能覆盖
		while true do
			task.wait(0.25)
			local api = _G.__zbFeatureApi
			if api and type(api.list) == "function" then
				local ok, list = pcall(api.list)
				if ok and type(list) == "table" then
					for _, f in ipairs(list) do
						local id = f.id
						if id and f.kind ~= "button" and not tostring(id):match("^auto:") then
							if f.active then
								_G.ActiveFeatures.Enable(id, nil, "toggle", f.title or id)
							else
								_G.ActiveFeatures.Disable(id)
							end
						end
					end
				end
			end
		end
	end)

	-- 隐藏自带的「按键绑定」面板：改为覆盖式显示后不再需要它
	task.spawn(function()
		while true do
			task.wait(0.5)
			if _G.ZB and _G.ZB.hotkeys then
				pcall(function()
					local lp = game:GetService("Players").LocalPlayer
					local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
					local panel = pg and pg:FindFirstChild("ZamlbloxKeybinds", true)
					if panel and panel:IsA("GuiObject") and panel.Visible then
						panel.Visible = false
					end
				end)
			end
		end
	end)
end

-- ZB 合并模块  End
-- ============================================================================
local u, L, O = game:GetService'Players', game:GetService'ReplicatedStorage', game:GetService'RunService'
local _ = u.LocalPlayer

do
    local function d(aa)
        local ab = type(aa) == 'table' and rawget(aa, 'gethui')

        if type(ab) ~= 'function' or rawget(aa, 'zamlhui') then
            return
        end

        local ac, ad = pcall(ab)

        if not (ac and (typeof(ad) == 'Instance' and ad:IsA'LayerCollector')) then
            return
        end

        rawset(aa, 'zamlhui', true)
        rawset(aa, 'gethui', function()
            local ae = ab()

            if typeof(ae) == 'Instance' and ae:IsA'LayerCollector' then
                return ae.Parent or game:GetService'CoreGui'
            end

            return ae
        end)
    end

    pcall(d, getfenv and getfenv(1))
    pcall(d, getgenv and getgenv())
end

local aa = {
    unloaded = false,
    conns = {},
    cleanups = {},
}

do
    local ab = getgenv and getgenv() or _G

    if type(ab.zaml) == 'table' and type(ab.zaml.unload) == 'function' then
        pcall(ab.zaml.unload)
    end
    if type(ab.__zamlbloxUnload) == 'function' then
        pcall(ab.__zamlbloxUnload)
    end

    function aa.connect(ac, ad)
        local ae, af = ac:Connect(ad), aa.conns

        af[#af + 1] = ae

        if #af % 200 == 0 then
            local ag = {}

            for ah, ai in ipairs(af)do
                if ai.Connected then
                    ag[#ag + 1] = ai
                end
            end

            aa.conns = ag
        end
        if aa.unloaded then
            ae:Disconnect()
        end

        return ae
    end
    function aa.onUnload(ac)
        aa.cleanups[#aa.cleanups + 1] = ac
    end
    function aa.unload()
        if aa.unloaded then
            return
        end

        aa.unloaded = true

        for ac, ad in ipairs(aa.conns)do
            pcall(function()
                ad:Disconnect()
            end)
        end

        aa.conns = {}

        for ac = #aa.cleanups, 1, -1 do
            pcall(aa.cleanups[ac])
        end

        aa.cleanups = {}

        if type(ab.zaml) == 'table' and ab.zaml.unload == aa.unload then
            ab.zaml = nil
        end
    end

    ab.__zamlbloxUnload = nil
    ab.zaml = {
        unload = aa.unload,
    }
end

local ab = true

do
    local ac, ad = 'ZamlbloxHubHandle', {}

    pcall(function()
        ad[#ad + 1] = game:GetService'CoreGui'
    end)
    pcall(function()
        if gethui then
            ad[#ad + 1] = gethui()
        end
    end)

    for ae, af in ipairs(ad)do
        local ag = af:FindFirstChild(ac)

        if ag and ag:IsA'BindableFunction' then
            pcall(function()
                ag:Invoke()
            end)
            pcall(function()
                ag:Destroy()
            end)
        end
    end

    if setthreadidentity then
        pcall(setthreadidentity, 8)
    end

    local ae = Instance.new'BindableFunction'

    ae.Name = ac
    ae.OnInvoke = function()
        aa.unload()
    end
    ae.Parent = ad[1]

    aa.onUnload(function()
        pcall(function()
            ae:Destroy()
        end)
    end)
end
do
    local ac = {
        WindUI = true,
        ['WindUI/Notifications'] = true,
        ['WindUI/Dropdowns'] = true,
        ['WindUI/Tooltips'] = true,
        ZamlNametags = true,
        ZamlbloxOverlay = true,
        ZamlbloxKeybinds = true,
        ZamlbloxBindPopup = true,
        ZamlbloxNametags = true,
        ZamlbloxSpectators = true,
        ZamlbloxActiveFeatures = true,
        ZamlbloxDynamicIsland = true,
        ZamlbloxScopeFx = true,
    }

    local function E(ad)
        if not ad then
            return
        end

        for ae, af in ipairs(ad:GetChildren())do
            if ac[af.Name] then
                pcall(function()
                    af:Destroy()
                end)
            end
        end
    end

    pcall(function()
        E(gethui and gethui())
    end)
    pcall(function()
        E(game:GetService'CoreGui')
    end)
    pcall(function()
        E(_:FindFirstChildOfClass'PlayerGui')
    end)
end

pcall(function()
    if setthreadidentity then
        pcall(setthreadidentity, 8)
    end
    if not (isfolder and (listfiles and (makefolder and isfile))) then
        return
    end

    for ac, ad in ipairs{
        'zaml',
        'zaml/bloxstrike',
        'WindUI',
        'WindUI/zaml',
    }do
        if not isfolder(ad) then
            makefolder(ad)
        end
    end

    if isfile'zaml/bloxstrike/.migrated' then
        return
    end

    local ac = 'Zamlblox'

    local function E(ad, ae)
        if not isfolder(ad) then
            return
        end
        if not isfolder(ae) then
            makefolder(ae)
        end

        for af, ag in ipairs(listfiles(ad))do
            local ah = (ag:gsub('\\', '/')):match'[^/]+$'

            if isfolder(ag) then
                E(ad .. ('/' .. ah), ae .. ('/' .. ah))
            elseif not isfile(ae .. ('/' .. ah)) then
                pcall(function()
                    writefile(ae .. ('/' .. ah), readfile(ag))
                end)
            end
        end
    end

    E(ac, 'zaml/bloxstrike')
    E('WindUI/' .. ac, 'WindUI/zaml/bloxstrike')
    writefile('zaml/bloxstrike/.migrated', '1')
end)

--==== 界面库：Obsidian（与 TSB 同款）====--
-- 原脚本用的是 WindUI；这里换成 TSB 使用的 Obsidian 库，
-- 首次运行下载到 zaml/obsidian/Library.lua，之后直接读缓存。
local ObsidianLibrary

do
	if setthreadidentity then
		pcall(setthreadidentity, 8)
	end

	local DIR = 'zaml/obsidian'
	local PATH = DIR .. '/Library.lua'
	local URLS = {
		'https://gitlab.com/aristooey/Obsidian/-/raw/main/Library.lua',
		'https://raw.githubusercontent.com/aristooey/Obsidian/refs/heads/main/Library.lua',
		'https://cdn.jsdelivr.net/gh/aristooey/Obsidian@main/Library.lua',
		'https://fastly.jsdelivr.net/gh/aristooey/Obsidian@main/Library.lua',
	}

	-- 本地兜底：如果 TSB 脚本跑过一次，Obsidian 已经缓存过，可以直接复用
	local PATHS = {
		PATH,
		'Revenant/obsidian/Library.lua',
		'Obsidian/Library.lua',
	}

	local source

	pcall(function()
		if isfolder and makefolder then
			if not isfolder'zaml' then
				makefolder'zaml'
			end
			if not isfolder(DIR) then
				makefolder(DIR)
			end
		end
	end)

	if isfile then
		for _, path in ipairs(PATHS) do
			if not source and isfile(path) then
				local ok, body = pcall(readfile, path)

				if ok and type(body) == 'string' and #body > 10000 then
					source = body

					if path ~= PATH then
						pcall(writefile, PATH, body)
					end
				end
			end
		end
	end

	if not source then
		for _, url in ipairs(URLS) do
			local ok, body = pcall(function()
				return game:HttpGet(url)
			end)

			if ok and type(body) == 'string' and #body > 10000 then
				source = body
				pcall(writefile, PATH, body)

				break
			end
		end
	end

	if not source then
		error'[YZ] 未能加载 Obsidian 界面库：请检查网络，或把 Library.lua 放到 zaml/obsidian/'
	end

	-- Obsidian 自带的英文界面文案（搜索框 / 手机悬浮按钮 / 颜色菜单等）
	-- 在载入前统一替换成中文，不改缓存文件，避免影响共用同一份库的其他脚本。
	local function LocalizeLibrary(text)
		local replacements = {
			{'PlaceholderText = "Search...",', 'PlaceholderText = "搜索...",'},
			{'PlaceholderText = "Search",', 'PlaceholderText = "搜索",'},
			{'PlaceholderText = "Key",', 'PlaceholderText = "按键",'},
			{'Text = Mode,', 'Text = ({ Always = "始终", Toggle = "开关", Hold = "按住", Press = "按下" })[Mode] or Mode,'},
			{'Library:AddDraggableButton("Toggle", function()', 'Library:AddDraggableButton("开关", function()'},
			{'Library:AddDraggableButton("Lock", function(self)', 'Library:AddDraggableButton("锁定", function(self)'},
			{'self:SetText(Library.CantDragForced and "Unlock" or "Lock")', 'self:SetText(Library.CantDragForced and "解锁" or "锁定")'},
			{'Text = "Remove",', 'Text = "移除",'},
			{'Text = "Copy color",', 'Text = "复制颜色",'},
			{'Text = "Paste color",', 'Text = "粘贴颜色",'},
			{'CopyColorButton.Text = "Copied color"', 'CopyColorButton.Text = "已复制颜色"'},
			{'PasteColorButton.Text = "Nothing to paste"', 'PasteColorButton.Text = "没有可粘贴的颜色"'},
			{'PasteColorButton.Text = "Pasted color"', 'PasteColorButton.Text = "已粘贴颜色"'},
			{'Text = "Join Server",', 'Text = "加入服务器",'},
			{'Text = "Execute",', 'Text = "执行",'},
			{'Text = "Error Message",', 'Text = "错误信息",'},
			{'Text = "Error",', 'Text = "错误",'},
		}
		local missing = {}

		for _, pair in ipairs(replacements) do
			local pattern = pair[1]:gsub('([^%w])', '%%%1')
			local count

			text, count = text:gsub(pattern, function()
				return pair[2]
			end)

			if count == 0 then
				missing[#missing + 1] = pair[1]
			end
		end

		if #missing > 0 and warn then
			warn('[YZ] Obsidian 文案汉化未匹配：' .. table.concat(missing, ' | '))
		end

		return text
	end

	source = LocalizeLibrary(source)

	local chunk, loadError = loadstring(source, '=obsidian')

	if not chunk then
		error('[YZ] Obsidian 解析失败：' .. tostring(loadError))
	end

	local ok, library = pcall(chunk)

	if not (ok and type(library) == 'table') then
		error('[YZ] Obsidian 初始化失败：' .. tostring(library))
	end

	ObsidianLibrary = library
end

--==== 界面：Obsidian（TSB 同款外观）====--
-- 原菜单基于 WindUI；这里换成 TSB 使用的 Obsidian 库重绘：
-- 窗口 / 标签页 / 左右分组 / 控件全部由 Obsidian 渲染，
-- 但保留原来的调用写法（Tab / Toggle / Slider / Dropdown ...），
-- 设置键（Flag）、回调、按键绑定、配置读写一律沿用原逻辑。
local ac
local ObsidianUI = {}

do
	local Lib = ObsidianLibrary
	local HttpService = game:GetService'HttpService'

	local Folder = 'zaml/bloxstrike'
	local ConfigFolder = Folder .. '/config'

	------------------------------------------------------------------
	-- 通用工具
	------------------------------------------------------------------
	local function EnsureFolder(path)
		if not (isfolder and makefolder) then
			return false
		end

		return (pcall(function()
			local built = ''

			for part in tostring(path):gmatch('[^/]+') do
				built = (built == '' and part) or (built .. ('/' .. part))

				if not isfolder(built) then
					makefolder(built)
				end
			end
		end))
	end

	local function ToColor(hex, fallback)
		if type(hex) ~= 'string' then
			return fallback
		end

		local ok, color = pcall(Color3.fromHex, hex)

		return (ok and typeof(color) == 'Color3') and color or fallback
	end

	local function DecimalsOf(value)
		local text = (string.format('%.4f', tonumber(value) or 0):gsub('0+$', ''))
		local decimals = text:match('%.(%d+)$')

		return decimals and #decimals or 0
	end

	local UniqueIndex = 0

	local function NextIndex(prefix)
		UniqueIndex = UniqueIndex + 1

		return tostring(prefix or 'WX') .. '_' .. UniqueIndex
	end

	------------------------------------------------------------------
	-- 主题：原 WindUI 调色板 → Obsidian Scheme
	------------------------------------------------------------------
	local DefaultPalette = {
		name = '默认',
		bg = {'#0F0F0F', '#0F0F0F'},
		panel = {'#191919', '#191919'},
		accent = {'#7D55FF', '#7D55FF'},
		text = '#FFFFFF',
		muted = '#A3A3A3',
		icon = '#FFFFFF',
		element = '#282828',
		hover = '#1F1F1F',
	}

	local PaletteList = {
        {
            name = 'Pink',
            bg = {
                '#1A0A14',
                '#2B0D22',
            },
            panel = {
                '#1F0C19',
                '#2A1024',
            },
            accent = {
                '#F472B6',
                '#DB2777',
            },
            text = '#FFEAF5',
            muted = '#C98BAE',
            icon = '#F9A8D4',
            element = '#2A1222',
            hover = '#3A1830',
        },
        {
            name = 'Yellow',
            bg = {
                '#15120A',
                '#221A06',
            },
            panel = {
                '#1A160B',
                '#241D0A',
            },
            accent = {
                '#FACC15',
                '#CA8A04',
            },
            text = '#FFF9E0',
            muted = '#C9B77A',
            icon = '#FDE68A',
            element = '#262011',
            hover = '#332B16',
        },
        {
            name = 'White',
            bg = {
                '#FAFAFA',
                '#E9E9EE',
            },
            panel = {
                '#FFFFFF',
                '#F4F4F5',
            },
            accent = {
                '#27272A',
                '#71717A',
            },
            text = '#09090B',
            muted = '#71717A',
            icon = '#3F3F46',
            element = '#FFFFFF',
            hover = '#F1F1F3',
            light = true,
        },
        {
            name = 'Black',
            bg = {
                '#000000',
                '#0A0A0A',
            },
            panel = {
                '#050505',
                '#0D0D0D',
            },
            accent = {
                '#FFFFFF',
                '#71717A',
            },
            text = '#FFFFFF',
            muted = '#8A8A8A',
            icon = '#D4D4D8',
            element = '#111111',
            hover = '#1C1C1C',
        },
        {
            name = 'Orange',
            bg = {
                '#170C05',
                '#261206',
            },
            panel = {
                '#1C0F07',
                '#26150A',
            },
            accent = {
                '#FB923C',
                '#EA580C',
            },
            text = '#FFF1E6',
            muted = '#C9977A',
            icon = '#FDBA74',
            element = '#28170C',
            hover = '#361F11',
        },
        {
            name = 'Lime',
            bg = {
                '#0A1306',
                '#122008',
            },
            panel = {
                '#0D1709',
                '#13210B',
            },
            accent = {
                '#A3E635',
                '#16A34A',
            },
            text = '#F1FFE6',
            muted = '#9DBB82',
            icon = '#BEF264',
            element = '#16220F',
            hover = '#1F2E15',
        },
        {
            name = 'Cyan',
            bg = {
                '#051317',
                '#072029',
            },
            panel = {
                '#07171C',
                '#0A2029',
            },
            accent = {
                '#22D3EE',
                '#0891B2',
            },
            text = '#E6FCFF',
            muted = '#7FB3BF',
            icon = '#67E8F9',
            element = '#0E222A',
            hover = '#142E38',
        },
        {
            name = 'Ocean',
            bg = {
                '#050B1A',
                '#0A1733',
            },
            panel = {
                '#08101F',
                '#0C1730',
            },
            accent = {
                '#60A5FA',
                '#2563EB',
            },
            text = '#E8F0FF',
            muted = '#8497C9',
            icon = '#93C5FD',
            element = '#101B33',
            hover = '#172545',
        },
        {
            name = 'Grape',
            bg = {
                '#0F0719',
                '#1C0D33',
            },
            panel = {
                '#130A1F',
                '#1B0F2E',
            },
            accent = {
                '#C084FC',
                '#7C3AED',
            },
            text = '#F5EDFF',
            muted = '#A68CC9',
            icon = '#D8B4FE',
            element = '#1D1230',
            hover = '#281A42',
        },
        {
            name = 'Mint',
            bg = {
                '#06130E',
                '#0A2019',
            },
            panel = {
                '#081711',
                '#0B2018',
            },
            accent = {
                '#6EE7B7',
                '#10B981',
            },
            text = '#E9FFF6',
            muted = '#86BFA8',
            icon = '#A7F3D0',
            element = '#0F2219',
            hover = '#152E23',
        },
        {
            name = 'Lavender',
            bg = {
                '#0F0C1A',
                '#1A1530',
            },
            panel = {
                '#131020',
                '#1A162D',
            },
            accent = {
                '#DDD6FE',
                '#A78BFA',
            },
            text = '#F4F1FF',
            muted = '#A59CC9',
            icon = '#C4B5FD',
            element = '#1C1830',
            hover = '#262040',
        },
        {
            name = 'Sunset',
            bg = {
                '#170812',
                '#260A14',
            },
            panel = {
                '#1B0B14',
                '#240D18',
            },
            accent = {
                '#FB923C',
                '#EC4899',
            },
            text = '#FFEFEA',
            muted = '#C98E9A',
            icon = '#FDA4AF',
            element = '#2A1220',
            hover = '#38182A',
        },
        {
            name = 'Synthwave',
            bg = {
                '#12061F',
                '#07142A',
            },
            panel = {
                '#150A24',
                '#0B1530',
            },
            accent = {
                '#FF2BD6',
                '#22D3EE',
            },
            text = '#F9EDFF',
            muted = '#A38CC9',
            icon = '#F0ABFC',
            element = '#1E1233',
            hover = '#2A1A45',
        },
        {
            name = 'Ice',
            bg = {
                '#08111A',
                '#0E1B29',
            },
            panel = {
                '#0B141F',
                '#101C2A',
            },
            accent = {
                '#E0F2FE',
                '#38BDF8',
            },
            text = '#F0F9FF',
            muted = '#8FB0C9',
            icon = '#BAE6FD',
            element = '#13202E',
            hover = '#1B2C3D',
        },
	}

	local ThemeData, ThemeOrder = {}, {}
	local CurrentTheme = '默认'

	local function ApplyTheme(name)
		local palette = ThemeData[name]

		if not palette then
			return false
		end

		Lib.Scheme.BackgroundColor = ToColor(palette.bg and palette.bg[1], Lib.Scheme.BackgroundColor)
		Lib.Scheme.MainColor = ToColor(palette.panel and palette.panel[1], Lib.Scheme.MainColor)
		Lib.Scheme.AccentColor = ToColor(palette.accent and palette.accent[1], Lib.Scheme.AccentColor)
		Lib.Scheme.OutlineColor = ToColor(palette.element, Lib.Scheme.OutlineColor)
		Lib.Scheme.FontColor = ToColor(palette.text, Lib.Scheme.FontColor)
		Lib.IsLightTheme = palette.light == true

		if Lib.UpdateColorsUsingRegistry then
			pcall(function()
				Lib:UpdateColorsUsingRegistry()
			end)
		end

		CurrentTheme = name

		return true
	end

	do
		for _, palette in ipairs(PaletteList) do
			if type(palette) == 'table' and type(palette.name) == 'string' then
				if not ThemeData[palette.name] then
					ThemeOrder[#ThemeOrder + 1] = palette.name
				end

				ThemeData[palette.name] = palette
			end
		end

		if not ThemeData[DefaultPalette.name] then
			table.insert(ThemeOrder, 1, DefaultPalette.name)
		end

		ThemeData[DefaultPalette.name] = DefaultPalette
	end

	------------------------------------------------------------------
	-- 设置键注册表（供配置读写 / 配置字符串使用）
	------------------------------------------------------------------
	local SharedFlags = {}

	local function RegisterFlag(flag, element)
		if type(flag) ~= 'string' or flag == '' then
			return
		end

		SharedFlags[flag] = element
	end

	------------------------------------------------------------------
	-- 配置读写：沿用 WindUI 的 JSON 结构，旧配置可以直接读
	--   { __version = 1, __elements = { 键 = { __type = 'Toggle', value = ... } }, __custom = { ... } }
	------------------------------------------------------------------
	local Parser = {}

	Parser.Toggle = {
		Save = function(element)
			return {__type = 'Toggle', value = element.Value == true}
		end,
		Load = function(element, data)
			element:Set(data.value == true)
		end,
	}

	Parser.Slider = {
		Save = function(element)
			return {__type = 'Slider', value = tonumber(element.Value and element.Value.Default) or 0}
		end,
		Load = function(element, data)
			local value = tonumber(data.value)

			if value then
				element:Set(value)
			end
		end,
	}

	Parser.Dropdown = {
		Save = function(element)
			return {__type = 'Dropdown', value = element.Value}
		end,
		Load = function(element, data)
			if data.value ~= nil then
				element:Set(data.value)
			end
		end,
	}

	Parser.Colorpicker = {
		Save = function(element)
			local color = element.Default

			return {
				__type = 'Colorpicker',
				value = typeof(color) == 'Color3' and (color:ToHex()) or 'FFFFFF',
				transparency = tonumber(element.Transparency) or 0,
			}
		end,
		Load = function(element, data)
			element:Set(data.value, data.transparency)
		end,
	}

	Parser.Input = {
		Save = function(element)
			return {__type = 'Input', value = tostring(element.Value or '')}
		end,
		Load = function(element, data)
			element:Set(data.value)
		end,
	}

	Parser.Keybind = {
		Save = function(element)
			return {__type = 'Keybind', value = tostring(element.Value or 'None')}
		end,
		Load = function(element, data)
			element:Set(data.value)
		end,
	}

	local Configs = {}
	local CurrentConfig

	local Config = {}
	Config.__index = Config

	function Config:Set(key, value)
		if type(key) ~= 'string' then
			return
		end

		self.CustomData[key] = value
	end

	function Config:Get(key)
		if type(key) ~= 'string' then
			return nil
		end

		return self.CustomData[key]
	end

	function Config:Register(flag, element)
		RegisterFlag(flag, element)
	end

	function Config:SetAsCurrent()
		CurrentConfig = self
	end

	function Config:Save()
		if not (writefile and HttpService) then
			return false
		end

		local data = {
			__version = 1,
			__elements = {},
			__custom = self.CustomData,
		}

		for flag, element in pairs(SharedFlags) do
			local parser = Parser[element.__type]

			if parser then
				local ok, saved = pcall(parser.Save, element)

				if ok and type(saved) == 'table' then
					data.__elements[flag] = saved
				end
			end
		end

		local ok, body = pcall(function()
			return HttpService:JSONEncode(data)
		end)

		if not ok or type(body) ~= 'string' then
			return false
		end

		EnsureFolder(ConfigFolder)

		return (pcall(writefile, self.Path, body))
	end

	function Config:Delete()
		if delfile then
			pcall(delfile, self.Path)
		elseif os and os.remove then
			pcall(os.remove, self.Path)
		end

		Configs[self.Name] = nil

		return true
	end

	local function OpenConfig(name)
		name = tostring(name or 'Zamlblox'):gsub('^%s+', ''):gsub('%s+$', '')

		if name == '' then
			name = 'Zamlblox'
		end
		if Configs[name] then
			return Configs[name]
		end

		local config = setmetatable({
			Name = name,
			Path = ConfigFolder .. '/' .. name .. '.json',
			Elements = SharedFlags,
			CustomData = {},
		}, Config)

		Configs[name] = config

		if isfile and isfile(config.Path) then
			local ok, body = pcall(readfile, config.Path)

			if ok and type(body) == 'string' then
				local decoded, data = pcall(function()
					return HttpService:JSONDecode(body)
				end)

				if decoded and type(data) == 'table' and type(data.__custom) == 'table' then
					config.CustomData = data.__custom
				end
			end
		end

		return config
	end

	local ConfigManager = {
		Parser = Parser,
	}

	function ConfigManager:CreateConfig(name)
		return OpenConfig(name)
	end

	function ConfigManager:GetConfig(name)
		if type(name) ~= 'string' or name == '' then
			return nil
		end

		return Configs[name]
	end

	function ConfigManager:AllConfigs()
		local list = {}

		if listfiles and isfolder and isfolder(ConfigFolder) then
			local ok, files = pcall(listfiles, ConfigFolder)

			if ok and type(files) == 'table' then
				for _, file in ipairs(files) do
					local name = tostring(file):match'([^/\\]+)%.json$'

					if name and name ~= '' then
						list[#list + 1] = name
					end
				end
			end
		end

		if #list == 0 then
			for name in pairs(Configs) do
				list[#list + 1] = name
			end
		end

		return list
	end

	------------------------------------------------------------------
	-- 控件公共逻辑
	------------------------------------------------------------------
	local function Snapshot(container)
		local map = {}

		for _, child in ipairs(container:GetChildren()) do
			map[child] = true
		end

		return map
	end

	local function FindNewFrame(container, before)
		for _, child in ipairs(container:GetChildren()) do
			if not before[child] and child:IsA'GuiObject' then
				return child
			end
		end

		return nil
	end

	local function ProxyFrame()
		local frame = Instance.new'Frame'

		frame.Name = 'WXProxy'
		frame.Size = UDim2.fromOffset(1, 1)
		frame.BackgroundTransparency = 1
		frame.BorderSizePixel = 0
		frame.Visible = false

		if Lib.ScreenGui then
			pcall(function()
				frame.Parent = Lib.ScreenGui
			end)
		end

		return frame
	end

	local ElementWeights = {
		Toggle = 1,
		Button = 1,
		Colorpicker = 1,
		Keybind = 1.2,
		Input = 1.4,
		Dropdown = 1.2,
		Slider = 1.4,
	}

	local function Finish(element, tab, layerInfo)
		if not (typeof(element.ElementFrame) == 'Instance') then
			element.ElementFrame = ProxyFrame()
		end

		if typeof(element.Default) ~= 'Color3' and element.__type == 'Colorpicker' then
			element.Default = Color3.new(1, 1, 1)
		end

		RegisterFlag(element.Flag, element)

		if tab then
			tab:Weigh(ElementWeights[element.__type] or 1)
		end

		if layerInfo then
			element.Layer = layerInfo
		end

		return element
	end

	------------------------------------------------------------------
	-- 各类控件
	------------------------------------------------------------------
	local function AddToggle(box, info, tab)
		local callback = info.Callback
		local element = {
			__type = 'Toggle',
			Title = info.Title,
			Flag = info.Flag,
			Value = info.Value == true,
		}

		local before = Snapshot(box.Container)
		local object
		local ok, err = pcall(function()
			object = box:AddToggle(NextIndex(info.Flag or 'Tog'), {
				Text = tostring(info.Title or '开关'),
				Default = element.Value,
				Tooltip = info.Desc,
				Callback = function(state)
					element.Value = state == true

					if callback then
						callback(element.Value)
					end
				end,
			})
		end)

		if not ok or not object then
			warn('[YZ] 开关创建失败：' .. tostring(info.Title) .. ' ' .. tostring(err))
		else
			element.Object = object
			element.ElementFrame = FindNewFrame(box.Container, before)
			element.Set = function(_, value)
				element.Value = value == true

				pcall(function()
					object:SetValue(element.Value)
				end)
			end
			element.Get = function()
				return element.Value
			end
			element.Destroy = function()
				pcall(function()
					object:Destroy()
				end)
			end
		end

		return Finish(element, tab)
	end

	local function AddSlider(box, info, tab)
		local callback = info.Callback
		local value = type(info.Value) == 'table' and info.Value or {}
		local min = tonumber(value.Min or info.Min) or 0
		local max = tonumber(value.Max or info.Max) or 100
		local default = tonumber(value.Default or info.Default) or min
		local step = tonumber(info.Step)
		local rounding = step and DecimalsOf(step) or math.max(DecimalsOf(min), DecimalsOf(default))

		if rounding > 4 then
			rounding = 4
		end

		local element = {
			__type = 'Slider',
			Title = info.Title,
			Flag = info.Flag,
			Value = {
				Min = min,
				Max = max,
				Default = default,
			},
		}

		local before = Snapshot(box.Container)
		local object
		local ok, err = pcall(function()
			object = box:AddSlider(NextIndex(info.Flag or 'Sld'), {
				Text = tostring(info.Title or '滑块'),
				Default = default,
				Min = min,
				Max = max,
				Rounding = rounding,
				Prefix = info.Prefix or '',
				Suffix = info.Suffix or '',
				Tooltip = info.Desc,
				Callback = function(newValue)
					newValue = tonumber(newValue) or default

					element.Value.Default = newValue

					if callback then
						callback(newValue)
					end
				end,
			})
		end)

		if not ok or not object then
			warn('[YZ] 滑块创建失败：' .. tostring(info.Title) .. ' ' .. tostring(err))
		else
			element.Object = object
			element.ElementFrame = FindNewFrame(box.Container, before)
			element.Set = function(_, newValue)
				newValue = tonumber(newValue) or default

				element.Value.Default = newValue

				pcall(function()
					object:SetValue(newValue)
				end)
			end
			element.Get = function()
				return element.Value.Default
			end
			element.Destroy = function()
				pcall(function()
					object:Destroy()
				end)
			end
		end

		return Finish(element, tab)
	end

	-- 下拉框显示文本：内部值保持英文（回调 / 配置仍按原值判断），
	-- 只在界面上显示中文，避免出现「Head / Body / Toggle」这类没翻译的选项。
	local DropdownText = {
		['瞄准部位'] = {
			['Head'] = '头部',
			['HumanoidRootPart'] = '躯干',
			['Closest to Crosshair'] = '准星最近',
			['Random'] = '随机',
		},
		['命中框'] = {
			['Head'] = '头部',
			['Body'] = '身体',
			['Multipoint'] = '多点',
			['Full Body'] = '全身',
		},
		['目标选择'] = {
			['Distance'] = '距离',
			['Crosshair'] = '准星',
			['Lowest HP'] = '最低血量',
		},
		['偏航基准'] = {
			['View'] = '视角',
			['At Targets'] = '目标位置',
		},
		['偏航'] = {
			['Backwards'] = '后仰',
			['Sideways'] = '侧偏',
			['Spin'] = '旋转',
			['Jitter'] = '抖动',
		},
		['俯仰'] = {
			['None'] = '无',
			['Down'] = '下',
			['Up'] = '上',
			['Jitter'] = '抖动',
		},
		['颜色模式'] = {
			['Enemy / Teammate'] = '敌我区分',
			['Team Side'] = '阵营',
			['Player Color'] = '玩家颜色',
		},
		['透视模式'] = {
			['Glow'] = '发光',
			['Outline'] = '描边',
			['Solid'] = '实心',
			['Pulse'] = '脉冲',
			['Rainbow'] = '彩虹',
			['Health'] = '血量',
		},
		['方框样式'] = {
			['Corner'] = '四角',
			['Full'] = '完整',
		},
		['吸附线起点'] = {
			['Bottom'] = '底部',
			['Center'] = '中部',
			['Top'] = '顶部',
		},
		['身体朝向跟随'] = {
			['Camera'] = '相机',
			['Sent Angles'] = '发送角度',
		},
		['开镜准线'] = {
			['Line'] = '线框',
			['Gradient'] = '渐变',
		},
		['透视材质'] = {
			['ForceField'] = '力场',
			['Neon'] = '霓虹',
			['Glass'] = '玻璃',
			['Flat'] = '平面',
		},
		['替换对象'] = {
			['Self'] = '自己',
			['Enemies'] = '敌人',
			['Teammates'] = '队友',
			['Everyone'] = '所有人',
		},
		['角色模型'] = {
			['Anarchist'] = '无政府主义者',
			['IDF'] = '以军',
			['Roblox Avatar'] = 'Roblox 头像',
			['Custom Model'] = '自定义模型',
		},
		['命中标记位置'] = {
			['Crosshair'] = '准星',
			['Where It Landed'] = '命中位置',
			['Both'] = '两者',
		},
		['命中标记动画'] = {
			['Fade'] = '淡出',
			['Expand'] = '扩散',
			['Shrink'] = '收缩',
			['Spin'] = '旋转',
		},
		['命中标记形状'] = {
			['X'] = '叉形',
			['Plus'] = '十字',
			['Square'] = '方形',
			['Circle'] = '圆形',
		},
		['轨迹样式'] = {
			['Line'] = '直线',
			['Beam'] = '光束',
			['Lightning'] = '闪电',
			['Laser'] = '激光柱',
		},
		['轨迹起点'] = {
			['Gun'] = '枪口',
			['Eye'] = '眼睛',
		},
		['侧移模式'] = {
			['Rage'] = 'rage',
			['Legit'] = '低调',
		},
		['天空盒类型'] = {
			['Galaxy'] = '银河',
			['Pink Sky'] = '粉色天空',
			['Sunset'] = '日落',
			['Night'] = '夜晚',
			['Evening'] = '黄昏',
			['Custom'] = '自定义',
		},
		['雾'] = {
			['Default'] = '默认',
			['None'] = '无',
			['Custom'] = '自定义',
		},
		['天气'] = {
			['Off'] = '关闭',
			['Snow'] = '雪',
			['Rain'] = '雨',
		},
		['手套类型'] = {
			['Default'] = '默认',
			['CT Glove'] = 'CT 手套',
			['T Glove'] = 'T 手套',
			['Sports Gloves'] = '运动手套',
			['Operator Gloves'] = '特工手套',
			['Driver Gloves'] = '驾驶手套',
			['Hand Wraps'] = '手部缠带',
		},
		['手套皮肤'] = {
			['Stock'] = '原版',
		},
		['主题'] = {
			['Pink'] = '粉色',
			['Yellow'] = '黄色',
			['White'] = '白色',
			['Black'] = '黑色',
			['Orange'] = '橙色',
			['Lime'] = '青柠',
			['Cyan'] = '青色',
			['Ocean'] = '海洋',
			['Grape'] = '葡萄',
			['Mint'] = '薄荷',
			['Lavender'] = '薰衣草',
			['Sunset'] = '日落',
			['Synthwave'] = '合成波',
			['Ice'] = '冰蓝',
			['默认'] = '默认',
		},
	}

	local function DropdownDisplay(labels, value)
		if type(value) == 'table' then
			local list = {}

			for index, item in ipairs(value) do
				list[index] = labels and labels[item] or item
			end

			return list
		end

		return labels and labels[value] or value
	end

	local function DropdownCanonical(reverse, labels, value)
		if type(value) == 'table' then
			local list = {}

			for index, item in ipairs(value) do
				list[index] = DropdownCanonical(reverse, labels, item)
			end

			return list
		end

		local canonical = reverse[value]

		if canonical ~= nil then
			return canonical
		end
		if labels then
			for key, label in pairs(labels) do
				if label == value then
					return key
				end
			end
		end

		return value
	end

	local function LocalizeDropdown(values, title)
		local labels = DropdownText[title]
		local display, reverse = {}, {}

		for index, value in ipairs(values) do
			local label = labels and labels[value] or value

			display[index] = label

			if reverse[label] == nil then
				reverse[label] = value
			end
		end

		return display, reverse, labels
	end

	local function AddDropdown(box, info, tab)
		local callback = info.Callback
		local values = type(info.Values) == 'table' and info.Values or {}
		local multi = info.Multi == true
		local displayValues, reverse, labels = LocalizeDropdown(values, info.Title)
		local element = {
			__type = 'Dropdown',
			Title = info.Title,
			Flag = info.Flag,
			Value = info.Value,
		}

		local before = Snapshot(box.Container)
		local object
		local ok, err = pcall(function()
			object = box:AddDropdown(NextIndex(info.Flag or 'Drp'), {
				Text = tostring(info.Title or '下拉框'),
				Values = displayValues,
				Default = DropdownDisplay(labels, info.Value),
				Multi = multi,
				Tooltip = info.Desc,
				Callback = function(newValue)
					local canonical = DropdownCanonical(reverse, labels, newValue)

					element.Value = canonical

					if callback then
						callback(canonical)
					end
				end,
			})
		end)

		if not ok or not object then
			warn('[YZ] 下拉框创建失败：' .. tostring(info.Title) .. ' ' .. tostring(err))
		else
			element.Object = object
			element.ElementFrame = FindNewFrame(box.Container, before)
			element.Set = function(_, newValue)
				element.Value = newValue

				pcall(function()
					object:SetValue(DropdownDisplay(labels, newValue))
				end)
			end
			element.Select = function(_, newValue)
				pcall(function()
					object:SetValue(DropdownDisplay(labels, newValue))
				end)
			end
			element.Refresh = function(_, newValues)
				if type(newValues) ~= 'table' then
					return
				end

				local refreshed, refreshedReverse = LocalizeDropdown(newValues, info.Title)

				reverse = refreshedReverse

				pcall(function()
					object:SetValues(refreshed)
				end)
			end
			element.Get = function()
				return element.Value
			end
			element.Destroy = function()
				pcall(function()
					object:Destroy()
				end)
			end
		end

		return Finish(element, tab)
	end

	local function AddButton(box, info, tab)
		local callback = info.Callback
		local element = {
			__type = 'Button',
			Title = info.Title,
			Flag = info.Flag,
		}

		local before = Snapshot(box.Container)
		local object
		local ok, err = pcall(function()
			object = box:AddButton({
				Text = tostring(info.Title or '按钮'),
				Tooltip = info.Desc,
				Func = function()
					if callback then
						callback(element)
					end
				end,
			})
		end)

		if not ok or not object then
			warn('[YZ] 按钮创建失败：' .. tostring(info.Title) .. ' ' .. tostring(err))
		else
			element.Object = object
			element.ElementFrame = FindNewFrame(box.Container, before)
			element.Set = function() end
			element.Destroy = function()
				pcall(function()
					object:Destroy()
				end)
			end
		end

		return Finish(element, tab)
	end

	local function AddInput(box, info, tab)
		local callback = info.Callback
		local element = {
			__type = 'Input',
			Title = info.Title,
			Flag = info.Flag,
			Value = tostring(info.Value or ''),
		}

		local before = Snapshot(box.Container)
		local object
		local ok, err = pcall(function()
			object = box:AddInput(NextIndex(info.Flag or 'Inp'), {
				Text = tostring(info.Title or '输入框'),
				Default = element.Value,
				Placeholder = tostring(info.Placeholder or ''),
				Finished = true,
				Tooltip = info.Desc,
				Callback = function(text)
					element.Value = tostring(text or '')

					if callback then
						callback(element.Value)
					end
				end,
			})
		end)

		if not ok or not object then
			warn('[YZ] 输入框创建失败：' .. tostring(info.Title) .. ' ' .. tostring(err))
		else
			element.Object = object
			element.ElementFrame = FindNewFrame(box.Container, before)
			element.Set = function(_, text)
				element.Value = tostring(text or '')

				pcall(function()
					object:SetValue(element.Value)
				end)
			end
			element.Get = function()
				return element.Value
			end
			element.Destroy = function()
				pcall(function()
					object:Destroy()
				end)
			end
		end

		return Finish(element, tab)
	end

	local function AddColorpicker(box, info, tab)
		local callback = info.Callback
		local default = typeof(info.Default) == 'Color3' and info.Default or Color3.new(1, 1, 1)

		local element = {
			__type = 'Colorpicker',
			Title = info.Title,
			Flag = info.Flag,
			Default = default,
			Transparency = tonumber(info.Transparency) or 0,
		}

		local before = Snapshot(box.Container)
		local label, picker
		local ok, err = pcall(function()
			label = box:AddLabel({Text = tostring(info.Title or '颜色')})

			if label then
				picker = label:AddColorPicker(NextIndex(info.Flag or 'Clr'), {
					Default = default,
					Title = tostring(info.Title or '颜色'),
					Callback = function(color)
						element.Default = color
						element.Transparency = picker and tonumber(picker.Transparency) or 0

						if callback then
							callback(color)
						end
					end,
				})
			end
		end)

		if not ok or not picker then
			warn('[YZ] 颜色选择器创建失败：' .. tostring(info.Title) .. ' ' .. tostring(err))
		else
			element.Object = picker
			element.Label = label
			element.ElementFrame = FindNewFrame(box.Container, before)
			element.Set = function(_, color, transparency)
				if type(color) == 'string' then
					color = ToColor(color, element.Default)
				end

				if typeof(color) ~= 'Color3' then
					return
				end

				element.Default = color
				element.Transparency = tonumber(transparency) or element.Transparency

				pcall(function()
					picker:SetValueRGB(color, element.Transparency)
				end)
			end
			element.Get = function()
				return element.Default
			end
			element.Destroy = function()
				pcall(function()
					if picker then
						picker:Destroy()
					end
					if label then
						label:Destroy()
					end
				end)
			end
		end

		return Finish(element, tab)
	end

	local function AddKeybind(box, info, tab)
		local callback = info.Callback
		local element = {
			__type = 'Keybind',
			Title = info.Title,
			Flag = info.Flag,
			Value = tostring(info.Value or 'None'),
		}

		local before = Snapshot(box.Container)
		local label, picker
		local ok, err = pcall(function()
			label = box:AddLabel({Text = tostring(info.Title or '按键')})

			if label then
				picker = label:AddKeyPicker(NextIndex(info.Flag or 'Key'), {
					Text = tostring(info.Title or '按键'),
					Default = element.Value,
					Mode = 'Press',
					Callback = function() end,
					ChangedCallback = function(keycode)
						local name = typeof(keycode) == 'EnumItem' and keycode.Name or tostring(keycode)

						element.Value = name

						if callback then
							callback(name)
						end
					end,
				})
			end
		end)

		if not ok or not picker then
			warn('[YZ] 按键绑定创建失败：' .. tostring(info.Title) .. ' ' .. tostring(err))
		else
			element.Object = picker
			element.Label = label
			element.ElementFrame = FindNewFrame(box.Container, before)
			element.Set = function(_, key)
				element.Value = tostring(key or 'None')

				pcall(function()
					picker:SetValue({element.Value, 'Press', {}})
				end)
			end
			element.Get = function()
				return element.Value
			end
			element.Destroy = function()
				pcall(function()
					if picker then
						picker:Destroy()
					end
					if label then
						label:Destroy()
					end
				end)
			end
		end

		return Finish(element, tab)
	end

	------------------------------------------------------------------
	-- 分组图标（找不到图标名时 Obsidian 会自动忽略，不会报错）
	------------------------------------------------------------------
	local SectionIcons = {
		['官方社区'] = 'users',
		['静默自瞄'] = 'crosshair',
		['枪械修改'] = 'wrench',
		['Rage'] = 'flame',
		['反自瞄'] = 'shield',
		['武器'] = 'gun',
		['透视（ESP）'] = 'eye',
		['透视 - 材质'] = 'layers',
		['透视 - 方框'] = 'square',
		['透视 - 信息'] = 'info',
		['透视 - 线条'] = 'spline',
		['透视 - 声音'] = 'volume-2',
		['第三人称'] = 'camera',
		['相机'] = 'focus',
		['视图模型透视'] = 'scan-eye',
		['角色替换'] = 'user-round',
		['命中效果'] = 'crosshair',
		['子弹轨迹'] = 'route',
		['命中音效'] = 'volume-1',
		['击杀音效'] = 'volume-2',
		['连跳'] = 'move-vertical',
		['自动侧移'] = 'move-horizontal',
		['光照'] = 'sun',
		['效果'] = 'sparkles',
		['天空盒'] = 'cloud',
		['皮肤更换器'] = 'palette',
		['手套'] = 'hand',
		['名称伪造'] = 'signature',
		['外观'] = 'brush',
		['配置'] = 'save',
		['窗口'] = 'app-window',
		['界面显示'] = 'layout-dashboard',
	}

	local TabDescriptions = {
		['战斗'] = '静默自瞄 / 武器修改',
		['rage'] = 'Ragebot / 反自瞄 / 换弹',
		['视觉'] = '透视 / 命中标记 / 轨迹',
		['移动'] = '连跳 / 自动侧移',
		['世界'] = '光照 / 天空盒 / 天气',
		['杂项'] = '名称伪造 / 配置 / 界面',
		['功能列表'] = '全部功能 / 按键绑定',
		['皮肤'] = '皮肤 / 手套 / 武器',
	}

	------------------------------------------------------------------
	-- 标签页 / 分组
	------------------------------------------------------------------
	local TabMeta = {}
	TabMeta.__index = TabMeta

	function TabMeta:Weigh(weight)
		self._weight[self._side] = (self._weight[self._side] or 0) + (tonumber(weight) or 1)
	end

	function TabMeta:Section(info)
		self._section = info or {}
		self._box = nil

		return self
	end

	-- 给需要自绘网格的页面（皮肤页）用：返回一个铺满标签页、可滚动的容器。
	-- Obsidian 的标签页没有 WindUI 的 UIElements，所以这里单独创建。
	function TabMeta:GetGridPage()
		local raw = self.Raw

		if not raw then
			return nil
		end
		if self._gridPage and self._gridPage.Parent then
			return self._gridPage
		end
		local parent = raw.Container

		if not parent and raw.Sides then
			local side = raw.Sides[1]

			parent = side and side.Parent
		end
		if not parent then
			return nil
		end

		local page = Instance.new'ScrollingFrame'

		page.Name = 'WXGridPage'
		page.BackgroundTransparency = 1
		page.BorderSizePixel = 0
		page.Size = UDim2.fromScale(1, 1)
		page.AutomaticCanvasSize = Enum.AutomaticSize.Y
		page.CanvasSize = UDim2.fromScale(0, 0)
		page.ScrollBarThickness = 0
		page.ScrollBarImageTransparency = 1
		page.ZIndex = 5
		page.Parent = parent

		local padding = Instance.new'UIPadding'

		padding.PaddingTop = UDim.new(0, 7)
		padding.PaddingBottom = UDim.new(0, 7)
		padding.PaddingLeft = UDim.new(0, 7)
		padding.PaddingRight = UDim.new(0, 7)
		padding.Parent = page

		self._gridPage = page

		return page
	end

	function TabMeta:Box()
		if self._box and not self._box.Destroyed then
			return self._box
		end

		local section = self._section or {}
		local side = (self._weight[1] <= self._weight[2]) and 1 or 2
		local box = self.Raw:AddGroupbox({
			Name = tostring(section.Title or self.Title),
			IconName = section.Icon or SectionIcons[section.Title],
			Side = side,
		})

		self._side = side
		self._weight[side] = self._weight[side] + 2
		self._box = box

		return box
	end

	function TabMeta:Toggle(info)
		return AddToggle(self:Box(), info or {}, self)
	end

	function TabMeta:Checkbox(info)
		return AddToggle(self:Box(), info or {}, self)
	end

	function TabMeta:Slider(info)
		return AddSlider(self:Box(), info or {}, self)
	end

	function TabMeta:Dropdown(info)
		return AddDropdown(self:Box(), info or {}, self)
	end

	function TabMeta:Button(info)
		return AddButton(self:Box(), info or {}, self)
	end

	function TabMeta:Input(info)
		return AddInput(self:Box(), info or {}, self)
	end

	function TabMeta:Colorpicker(info)
		return AddColorpicker(self:Box(), info or {}, self)
	end

	function TabMeta:Keybind(info)
		return AddKeybind(self:Box(), info or {}, self)
	end

	function TabMeta:Paragraph(info)
		info = info or {}
		info.Title = info.Title or info.Content or ''

		return AddButton(self:Box(), info, self)
	end

	------------------------------------------------------------------
	-- 浮动面板（按键提示用）
	------------------------------------------------------------------
	local PanelMeta = {}
	PanelMeta.__index = PanelMeta

	function PanelMeta:SetVisible(visible)
		self.Frame.Visible = visible == true
	end

	function PanelMeta:Destroy()
		pcall(function()
			self.Frame:Destroy()
		end)
	end

	local function CreatePanel(info)
		info = info or {}

		local parent = Lib.ScreenGui

		if not parent then
			local ok, gui = pcall(function()
				return (gethui or function()
					return game:GetService'CoreGui'
				end)()
			end)

			parent = (ok and gui) or game:GetService'CoreGui'
		end

		local frame = Instance.new'Frame'

		frame.Name = info.Name or 'YZPanel'
		frame.AnchorPoint = info.AnchorPoint or Vector2.new(0, 0)
		frame.Position = info.Position or UDim2.new(0, 16, 0.5, -80)
		frame.Size = info.Size or UDim2.fromOffset(160, 80)
		frame.BackgroundColor3 = Lib.Scheme.MainColor
		frame.BackgroundTransparency = 0.1
		frame.BorderSizePixel = 0
		frame.Visible = info.Visible == true
		frame.ZIndex = 60
		frame.Parent = parent

		local corner = Instance.new'UICorner'

		corner.CornerRadius = UDim.new(0, 10)
		corner.Parent = frame

		local stroke = Instance.new'UIStroke'

		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Color = Lib.Scheme.OutlineColor
		stroke.Thickness = 1
		stroke.Transparency = 1
		stroke.Parent = frame

		local title = Instance.new'TextLabel'

		title.Name = 'Title'
		title.BackgroundTransparency = 1
		title.Position = UDim2.fromOffset(10, 6)
		title.Size = UDim2.new(1, -20, 0, 18)
		title.Font = Enum.Font.GothamBold
		title.Text = tostring(info.Title or '')
		title.TextColor3 = ToColor(info.TitleColor and info.TitleColor:ToHex(), Lib.Scheme.FontColor)
		title.TextSize = 13
		title.TextXAlignment = Enum.TextXAlignment.Left
		title.ZIndex = 61
		title.Parent = frame

		local content = Instance.new'Frame'

		content.Name = 'Content'
		content.BackgroundTransparency = 1
		content.Position = UDim2.fromOffset(6, 27)
		content.Size = UDim2.new(1, -12, 1, -33)
		content.ZIndex = 61
		content.Parent = frame

		local dragStart, startPosition, dragConnection

		title.Active = true

		title.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
				return
			end

			dragStart = input.Position
			startPosition = frame.Position

			if dragConnection then
				dragConnection:Disconnect()
			end

			dragConnection = input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragStart = nil

					if dragConnection then
						dragConnection:Disconnect()
						dragConnection = nil
					end
				elseif dragStart then
					local delta = input.Position - dragStart

					frame.Position = UDim2.new(
						startPosition.X.Scale,
						startPosition.X.Offset + delta.X,
						startPosition.Y.Scale,
						startPosition.Y.Offset + delta.Y
					)
				end
			end)
		end)

		return setmetatable({
			Frame = frame,
			Content = content,
			Title = title,
			Stroke = stroke,
		}, PanelMeta)
	end

	------------------------------------------------------------------
	-- 窗口
	------------------------------------------------------------------
	local WindowMeta = {}
	WindowMeta.__index = WindowMeta

	function WindowMeta:Tab(info)
		info = info or {}

		local title = tostring(info.Title or '标签页')
		local raw = self.Raw:AddTab(title, info.Icon, info.Description or TabDescriptions[title])

		local tab = setmetatable({
			Raw = raw,
			Title = title,
			Icon = info.Icon,
			SectionTitle = nil,
			_weight = {0, 0},
			_side = 1,
			_box = nil,
			_section = nil,
		}, TabMeta)

		self.Tabs[#self.Tabs + 1] = tab

		return tab
	end

	function WindowMeta:Section(info)
		info = info or {}

		-- 原版 WindUI 里这是「侧栏分组」，一个分组下面挂多个标签页；
		-- Obsidian 没有分组，这里压平成独立标签页：第一页用分组名，
		-- 其余用「分组前两字·页面名」，既保留归属感也不会重名。
		local title = tostring(info.Title or '分组')
		local created = 0

		return {
			Title = title,
			Icon = info.Icon,
			Tab = function(_, tabInfo)
				created = created + 1

				local name = title
				local inner = tabInfo and tabInfo.Title

				if created > 1 and type(inner) == 'string' and inner ~= '' then
					local prefix = title

					if utf8 and utf8.offset then
						local stop = (utf8.offset(title, 3) or (#title + 1)) - 1

						prefix = title:sub(1, stop)
					end

					name = prefix .. '·' .. inner
				end

				return WindowMeta.Tab(self, {
					Title = name,
					Icon = info.Icon,
					Description = tabInfo and tabInfo.Description,
				})
			end,
		}
	end

	function WindowMeta:Dialog(info)
		info = info or {}

		local buttons = {}
		local list = info.Buttons or {}

		for index, button in ipairs(list) do
			local variant = button.Variant

			if variant == 'Secondary' then
				variant = 'Ghost'
			end

			buttons['WXButton' .. index] = {
				Title = tostring(button.Title or '确定'),
				Variant = variant or 'Primary',
				Order = index,
				Callback = button.Callback,
			}
		end

		local ok, dialog = pcall(function()
			return self.Raw:AddDialog(NextIndex('WXDialog'), {
				Title = tostring(info.Title or 'WX HUB'),
				Description = tostring(info.Content or ''),
				AutoDismiss = true,
				OutsideClickDismiss = true,
				FooterButtons = buttons,
			})
		end)

		if not ok then
			warn('[YZ] 弹窗创建失败：' .. tostring(dialog))
		end

		return dialog
	end

	function WindowMeta:SetToggleKey(key)
		if typeof(key) == 'EnumItem' then
			Lib.ToggleKeybind = key
		end
	end

	function WindowMeta:SetBackgroundImage(image)
		pcall(function()
			self.Raw:SetBackgroundImage(image)
		end)
	end

	function WindowMeta:SetBackgroundImageTransparency(transparency)
		pcall(function()
			self.Raw:SetBackgroundImageTransparency(transparency)
		end)
	end

	function WindowMeta:IsResizable() end

	function WindowMeta:SetPanelBackground() end

	function WindowMeta:OnDestroy(callback)
		if type(callback) == 'function' then
			Lib:OnUnload(callback)
		end
	end

	--------------------------------------------------------------
	-- 对外兼容层（原来脚本里的 ac）
	--------------------------------------------------------------
	local Facade = setmetatable({}, {
		__index = Lib,
	})

	Facade.Creator = {
		Font = 'rbxasset://fonts/families/GothamSSm.json',
		GetThemeProperty = function(_, key)
			if key == 'Text' then
				return Lib.Scheme.FontColor
			elseif key == 'Placeholder' then
				return Lib.Scheme.FontColor:Lerp(Lib.Scheme.MainColor, 0.45)
			elseif key == 'Primary' or key == 'Accent' then
				return Lib.Scheme.AccentColor
			elseif key == 'ElementBackground' then
				return Lib.Scheme.MainColor
			elseif key == 'ElementBackgroundHover' then
				return Lib.Scheme.MainColor:Lerp(Lib.Scheme.AccentColor, 0.08)
			elseif key == 'Background' or key == 'Dialog' then
				return Lib.Scheme.BackgroundColor
			end

			return nil
		end,
	}

	function Facade:CreateWindow(info)
		info = info or {}

		local size = info.Size

		if typeof(size) ~= 'UDim2' then
			size = UDim2.fromOffset(900, 560)
		end

		local ok, raw = pcall(function()
			return Lib:CreateWindow({
				Title = tostring(info.Title or 'WX HUB'),
				Footer = tostring(info.Author or ''),
				Icon = info.Icon,
				IconSize = UDim2.fromOffset(30, 30),
				Size = size,
				CornerRadius = 10,
				AutoShow = true,
				Center = true,
				Resizable = true,
				ShowCustomCursor = false,
				NotifySide = 'Right',
				ToggleKeybind = info.ToggleKey or Enum.KeyCode.K,
				MinContainerWidth = 240,
				SidebarCompacted = false,
				EnableCompacting = true,
				EnableSidebarResize = false,
				Animations = {
					ToggleWindow = true,
					TabSwitch = true,
					Groupbox = true,
					Dropdown = true,
					KeyPicker = true,
				},
			})
		end)

		if not ok or not raw then
			error('[YZ] Obsidian 窗口创建失败：' .. tostring(raw))
		end

		Lib.ForceCheckbox = true
		Lib:SetNotifySide('Right')

		local window = setmetatable({
			Raw = raw,
			Tabs = {},
			ConfigManager = ConfigManager,
			PendingFlags = nil,
			UIElements = nil,
			Closed = false,
			Destroyed = false,
			Size = size,
		}, WindowMeta)

		window.ConfigManager:CreateConfig('Zamlblox'):SetAsCurrent()

		Lib:OnUnload(function()
			window.Destroyed = true
		end)

		-- 同步「窗口是否关闭」，原来的按键弹窗/提示逻辑靠这个字段判断
		local runService = game:GetService'RunService'
		local syncConnection = runService.RenderStepped:Connect(function()
			window.Closed = not Lib.Toggled
		end)

		Lib:OnUnload(function()
			pcall(function()
				syncConnection:Disconnect()
			end)
		end)

		return window
	end

	function Facade:Unload()
		if Lib.Unloaded then
			return
		end

		Lib:Unload()
	end

	function Facade:Panel(info)
		return CreatePanel(info)
	end

	function Facade:GetThemes()
		local list = {}

		for _, name in ipairs(ThemeOrder) do
			list[name] = true
		end

		return list
	end

	function Facade:GetCurrentTheme()
		return CurrentTheme
	end

	function Facade:SetTheme(name)
		return ApplyTheme(name)
	end

	function Facade:AddTheme(info)
		if type(info) == 'table' and type(info.Name) == 'string' then
			if not ThemeData[info.Name] then
				ThemeOrder[#ThemeOrder + 1] = info.Name
			end

			ThemeData[info.Name] = ThemeData[info.Name] or {
				name = info.Name,
				bg = {'#0F0F0F', '#0F0F0F'},
				panel = {'#191919', '#191919'},
				accent = {'#7D55FF', '#7D55FF'},
				text = '#FFFFFF',
				muted = '#A3A3A3',
				icon = '#FFFFFF',
				element = '#282828',
				hover = '#1F1F1F',
			}
		end
	end

	function Facade:Notify(info, extra)
		if type(info) == 'table' then
			local ok, result = pcall(function()
				return Lib:Notify({
					Title = tostring(info.Title or info.title or 'YZ HUB'),
					Description = tostring(info.Content or info.Description or info.description or ''),
					Time = tonumber(info.Duration or info.Time) or 4,
					Icon = info.Icon,
				})
			end)

			return ok and result or nil
		end

		local ok, result = pcall(function()
			return Lib:Notify(info, extra)
		end)

		return ok and result or nil
	end

	ObsidianUI.Library = Lib
	ObsidianUI.Window = Facade
	ObsidianUI.ConfigManager = ConfigManager
	ObsidianUI.Themes = ThemeData
	ObsidianUI.CreatePanel = CreatePanel

	ac = Facade
end

task.wait()

if setthreadidentity then
    pcall(setthreadidentity, 8)
end

local ad = ac:CreateWindow{
    Title = 'YZ HUB｜BLOX STRiKE',
    IconSize = 38,
    Author = 'y 制作｜BLOX STRiKE',
    Folder = 'zaml/bloxstrike',
    Size = (function()
        local ad, ae = 960, 600

        pcall(function()
            if isfile and isfile'zaml/bloxstrike/window.json' then
                local af = (game:GetService'HttpService'):JSONDecode(readfile'zaml/bloxstrike/window.json')

                if tonumber(af.w) and tonumber(af.h) then
                    ad, ae = math.max(af.w, 420), math.max(af.h, 260)
                end
            end
        end)

        return UDim2.fromOffset(ad, ae)
    end)(),
    MinSize = Vector2.new(420, 260),
    MaxSize = Vector2.new(8192, 8192),
    Theme = '默认',
    Transparent = true,
    Acrylic = true,
    OutlineTransparency = 0,
    OutlineThickness = 5,
    OutlineAnimated = true,
    OutlineSpeed = 90,
    SideBarWidth = 200,
    HideSearchBar = false,
    ScrollBarEnabled = true,
    ToggleKey = Enum.KeyCode.K,
    NewElements = false,
    OpenButton = {
        Title = 'YZ HUB',
        Enabled = true,
        OnlyMobile = true,
        DragHandle = false,
        IconSize = 30,
        StrokeThickness = 5,
        OutlineAnimated = true,
        OutlineSpeed = 90,
    },
}

ad:SetPanelBackground(false)

--==== 窗口背景图：交给 Obsidian 自带的背景图接口 ====--
do
    local WALLPAPER_URL = 'https://i.postimg.cc/3wd5nmQj/zhe-feng-bi-zhi-er-ci-yuan-nu-hai-chu-yin-wei-lai.jpg'
    local WALLPAPER_PATH = 'zaml/bloxstrike/wallpaper.jpg'
    local FALLBACK_ID = '' -- 想换图就填自己的 rbxassetid://ID，或者直接改上面的链接

    local image = FALLBACK_ID ~= '' and FALLBACK_ID or WALLPAPER_URL

    -- 之前下载过就直接读本地文件，避免二次下载
    if isfile and isfile(WALLPAPER_PATH) and getcustomasset then
        local ok, id = pcall(getcustomasset, WALLPAPER_PATH)

        if ok and type(id) == 'string' and id ~= '' then
            image = id
        end
    end

    pcall(function()
        ad:SetBackgroundImage(image)
        ad:SetBackgroundImageTransparency(0.72) -- 0 最清晰，1 全透明
    end)
end

ad:OnDestroy(function()
    aa.unload()
end)

aa.onUnload(function()
    pcall(function()
        ac:Unload()
    end)
end)
task.wait()

if setthreadidentity then
    pcall(setthreadidentity, 8)
end

pcall(function()
    local ae = 'zaml/bloxstrike/config/Zamlblox.json'

    if not (isfile and isfile(ae)) then
        return
    end

    local af = (game:GetService'HttpService'):JSONDecode(readfile(ae))
    local ag = (af.__elements or af).theme
    local ah = type(ag) == 'table' and ag.value

    if type(ah) == 'table' then
        ah = ah[1]
    end
    if type(ah) == 'string' and ah ~= ac:GetCurrentTheme() then
        ac:SetTheme(ah)
    end
end)

local ae

pcall(function()
    ae = ad.ConfigManager:CreateConfig'Zamlblox'

    if ae then
        ae:SetAsCurrent()
    end
end)

local af, ag, ah, ai, aj = ae, 'Zamlblox', nil, nil, nil

local function K()
    local ak, al = pcall(function()
        return ad.ConfigManager:AllConfigs()
    end)

    al = (ak and type(al) == 'table') and al or {}

    local am = false

    for an, ao in ipairs(al)do
        if ao == ag then
            am = true

            break
        end
    end

    if not am then
        table.insert(al, ag)
    end

    table.sort(al)

    return al
end

local ak

(function()
    local al, am, an, ao, ap, aq, ar, as, at, au, av, aw = game:GetService'UserInputService', game:GetService'TweenService', game:GetService'TextService', game:GetService'HttpService', Color3.fromRGB(255, 255, 255), {}, {}, {}, {}, nil, nil, {}

    local function a(ax)
        if ax.UserInputType == Enum.UserInputType.Keyboard then
            if ax.KeyCode == Enum.KeyCode.Unknown then
                return nil
            end

            return ax.KeyCode.Name
        elseif ax.UserInputType == Enum.UserInputType.MouseButton1 then
            return 'MouseLeft'
        elseif ax.UserInputType == Enum.UserInputType.MouseButton2 then
            return 'MouseRight'
        elseif ax.UserInputType == Enum.UserInputType.MouseButton3 then
            return 'MouseMiddle'
        end

        return nil
    end

    local ax = ac:Panel{
        Name = 'ZamlbloxKeybinds',
        Title = '按键绑定',
        TitleColor = ap,
        OutlineThickness = 5,
        Size = UDim2.fromOffset(160, 80),
        Position = UDim2.new(0, 16, 0.5, -80),
        AnchorPoint = Vector2.new(0, 0),
        Visible = false,
    }

    do
        local ay = 'zaml/bloxstrike/keybinds_position.json'

        pcall(function()
            if not (isfile and isfile(ay)) then
                return
            end

            local az = ao:JSONDecode(readfile(ay))

            if type(az) ~= 'table' or not (tonumber(az.xs) and (tonumber(az.xo) and (tonumber(az.ys) and tonumber(az.yo)))) then
                return
            end

            local aA = workspace.CurrentCamera.ViewportSize
            local aB, aC = math.clamp(az.xs * aA.X + az.xo, 0, math.max(0, aA.X - 60)), math.clamp(az.ys * aA.Y + az.yo, 0, math.max(0, aA.Y - 40))

            ax.Frame.Position = UDim2.fromOffset(aB, aC)
        end)

        local az = 0

        aa.connect(ax.Frame:GetPropertyChangedSignal'Position', function()
            az = az + 1

            local aA = az

            task.delay(0.4, function()
                if aA ~= az or not writefile then
                    return
                end

                local aB = ax.Frame.Position

                pcall(function()
                    if isfolder and (makefolder and not isfolder'zaml/bloxstrike') then
                        if not isfolder'zaml' then
                            makefolder'zaml'
                        end

                        makefolder'zaml/bloxstrike'
                    end

                    writefile(ay, ao:JSONEncode{
                        xs = aB.X.Scale,
                        xo = aB.X.Offset,
                        ys = aB.Y.Scale,
                        yo = aB.Y.Offset,
                    })
                end)
            end)
        end)
    end

    aa.onUnload(function()
        if au then
            pcall(function()
                au:Destroy()
            end)
        end

        pcall(function()
            ax:Destroy()
        end)
    end)

    local ay = Instance.new'UIListLayout'

    ay.Padding = UDim.new(0, 4)
    ay.SortOrder = Enum.SortOrder.LayoutOrder
    ay.Parent = ax.Content

    local az = Instance.new'UIPadding'

    az.PaddingTop = UDim.new(0, 6)
    az.Parent = ax.Content

    local function e(aA, aB, aC)
        return (an:GetTextSize(aA, aB, aC, Vector2.new(1000, 100))).X
    end

    local aA = {}

    local function o(aB)
        if aA[aB] then
            return aA[aB]
        end

        local aC = Instance.new'Frame'

        aC.Size = UDim2.new(1, 0, 0, 18)
        aC.BackgroundTransparency = 1
        aC.LayoutOrder = aB
        aC.Parent = ax.Content

        local aD = Instance.new'TextLabel'

        aD.Size = UDim2.new(1, -56, 1, 0)
        aD.BackgroundTransparency = 1
        aD.Font = Enum.Font.GothamBold
        aD.TextSize = 14
        aD.TextColor3 = ap
        aD.TextXAlignment = Enum.TextXAlignment.Left
        aD.Parent = aC

        local aE = Instance.new'TextLabel'

        aE.Size = UDim2.new(0, 56, 1, 0)
        aE.Position = UDim2.new(1, -56, 0, 0)
        aE.BackgroundTransparency = 1
        aE.Font = Enum.Font.GothamBold
        aE.TextSize = 14
        aE.TextColor3 = ap
        aE.TextXAlignment = Enum.TextXAlignment.Right
        aE.Parent = aC
        aA[aB] = {
            row = aC,
            label = aD,
            key = aE,
        }

        return aA[aB]
    end
    local function n()
        local aB = {}

        for aC, aD in ipairs(as)do
            local aE, aF = aq[aD], ar[aD]

            if aE and aF then
                local aG

                if aE.mode == 'Always' then
                    aG = true
                elseif aE.mode == 'Hold' then
                    aG = at[aD] == true
                else
                    aG = aF.isActive and aF.isActive() or false
                end
                if aG then
                    aB[#aB + 1] = {
                        name = (tostring(aF.title or aD)):lower(),
                        key = (aE.mode == 'Always' and 'on' or tostring(aE.key)):lower(),
                    }
                end
            end
        end

        return aB
    end
    local function G()
        return ax.Frame:FindFirstChildOfClass'UIStroke'
    end

    local aB, aC, aD = false, 0, {}

    local function Y()
        for aE, aF in ipairs(aD)do
            pcall(function()
                aF:Cancel()
            end)
        end

        aD = {}
    end
    local function H(aE, aF, aG, aH, aI)
        if not aE then
            return nil
        end

        local aJ = am:Create(aE, TweenInfo.new(aF, aH or Enum.EasingStyle.Quint, aI or Enum.EasingDirection.Out), aG)

        aD[#aD + 1] = aJ

        aJ:Play()

        return aJ
    end
    local function i()
        ax.Frame.BackgroundTransparency = 0.1

        local aE = G()

        if aE then
            aE.Transparency = 0
        end
        if ax.Title then
            ax.Title.TextTransparency = 0
        end
    end
    local function B()
        local aE = ab ~= false and n() or {}

        if #aE == 0 then
            if aB then
                aB = false
                aC = aC + 1

                local aF = aC

                Y()

                for aG = 1, #aA, 1 do
                    aA[aG].row.Visible = false
                end

                if ax.Title then
                    H(ax.Title, 0.12, {TextTransparency = 1})
                end

                H(ax.Frame, 0.22, {BackgroundTransparency = 1})

                local aG = G()

                if aG then
                    H(aG, 0.22, {Transparency = 1})
                end

                local aH = H(ax.Frame, 0.28, {
                    Size = UDim2.fromOffset(0, 0),
                }, Enum.EasingStyle.Exponential, Enum.EasingDirection.InOut)

                if aH then
                    aH.Completed:Once(function()
                        if aF == aC then
                            ax:SetVisible(false)
                        end
                    end)
                else
                    ax:SetVisible(false)
                end
            end

            return
        end

        for aF = 1, #aA, 1 do
            aA[aF].row.Visible = false
        end

        local aF = e('按键绑定', 16, Enum.Font.GothamBold)

        for aG, aH in ipairs(aE)do
            local aI = o(aG)

            aI.row.Visible = true
            aI.label.Text = aH.name
            aI.label.TextColor3 = ap
            aI.key.Text = '[' .. (aH.key .. ']')
            aI.key.TextColor3 = ap
            aF = math.max(aF, (e(aH.name, 14, Enum.Font.GothamBold) + 20) + e('[' .. (aH.key .. ']'), 14, Enum.Font.GothamBold))
        end

        local aG, aH = math.clamp(aF + 28, 130, 340), (34 + #aE * 22) + 8

        aC = aC + 1

        Y()

        if not aB then
            aB = true

            ax:SetVisible(true)
            i()

            ax.Frame.Size = UDim2.fromOffset(aG, 0)
        else
            i()
        end

        H(ax.Frame, 0.2, {
            Size = UDim2.fromOffset(aG, aH),
        })
    end
    local function s(aE)
        pcall(function()
            local aF = af or ae

            if not aF then
                return
            end

            aF:Set('zamlBinds', ao:JSONEncode(aq))

            if aE ~= false then
                aF:Save()
            end
        end)
    end
    local function g(aE, aF, aG)
        aq[aE] = {
            key = aF,
            mode = aG,
        }

        local aH = ar[aE]

        if aH and (aG == 'Always' and aH.kind == 'toggle') then
            aH.setState(true)
        end

        s()
        B()
    end
    local function f(aE)
        aq[aE] = nil
        at[aE] = nil

        s()
        B()
    end

    local aE, aF, aG = nil, false, nil

    local function U()
        if aG and aG.Parent then
            return aG
        end
        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end

        aG = Instance.new'ScreenGui'
        aG.Name = 'ZamlbloxBindPopup'
        aG.IgnoreGuiInset = true
        aG.ResetOnSpawn = false
        aG.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
        aG.DisplayOrder = 2147483025
        aG.Parent = gethui and gethui() or game:GetService'CoreGui'

        return aG
    end

    aa.onUnload(function()
        if aG then
            pcall(function()
                aG:Destroy()
            end)
        end
    end)

    local aH = game:GetService'GuiService'

    local function m()
        return al:GetMouseLocation() - aH:GetGuiInset()
    end
    local function j(aI, aJ)
        if not (aI and (aI.Parent and aI.Visible)) then
            return false
        end

        local aK, aL = aI.AbsolutePosition, aI.AbsoluteSize

        return aJ.X >= aK.X and (aJ.X <= aK.X + aL.X and (aJ.Y >= aK.Y and aJ.Y <= aK.Y + aL.Y))
    end

    local aI = ac.Creator
    local aJ = aI and aI.Font or 'rbxassetid://12187365364'

    local function F(aK, aL)
        local aM, aN = pcall(function()
            return aI.GetThemeProperty(aK, ac.Theme)
        end)

        if aM then
            if typeof(aN) == 'Color3' then
                return aN
            end
            if type(aN) == 'table' and typeof(aN.Color) == 'ColorSequence' then
                return aN.Color.Keypoints[1].Value, aN
            end
        end

        return aL
    end
    local function t(aK)
        local aL, aM = pcall(function()
            return aI.Icon'chevron-down'
        end)

        if not (aL and (type(aM) == 'table' and aM[1])) then
            return nil
        end

        local aN = Instance.new'ImageLabel'

        aN.BackgroundTransparency = 1
        aN.Image = aM[1]
        aN.ImageRectSize = aM[2].ImageRectSize
        aN.ImageRectOffset = aM[2].ImageRectPosition
        aN.Size = UDim2.fromOffset(14, 14)
        aN.AnchorPoint = Vector2.new(1, 0.5)
        aN.Position = UDim2.new(1, -7, 0.5, 0)
        aN.Parent = aK

        return aN
    end

    local aK, aL, aM, aN, aO = 158, 36, 5, 26, 64
    local aP, aQ = (aK - aO) - aM * 3, {
        'Hold',
        'Toggle',
    }
    local ModeText = {
        Hold = '按住',
        Toggle = '开关',
        Always = '始终',
    }
    local KeyText = {
        MouseLeft = '左键',
        MouseRight = '右键',
        MouseMiddle = '中键',
    }

    local function zT(aR, anchor)
        if au then
            pcall(function()
                au:Destroy()
            end)

            au = nil
        end
        if aE then
            aE:Disconnect()

            aE = nil
        end

        aF = false

        local aS = ar[aR]
        local aU = anchor or (aS and aS.frame)

        if typeof(aU) ~= 'Instance' then
            return
        end

        local aV, aW, aX, aY = F('Text', ap), F('Placeholder', Color3.fromRGB(160, 160, 170)), F('Primary', Color3.fromRGB(129, 140, 248)), F('ElementBackground', Color3.fromRGB(30, 30, 38))
        local aZ, a_, a0 = F('ElementBackgroundHover', aY:Lerp(ap, 0.06)), F('Background', Color3.fromRGB(16, 16, 20))

        local function c(a1, a2)
            local a3 = Instance.new'UICorner'

            a3.CornerRadius = UDim.new(0, a2)
            a3.Parent = a1
        end
        local function Q(a1, a2, a3, a4)
            local a5 = Instance.new'UIStroke'

            a5.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
            a5.Color, a5.Transparency, a5.Thickness = a2, a3, a4 or 1
            a5.Parent = a1

            return a5
        end
        local function b(a1)
            a1.BackgroundColor3 = a_
            a1.BackgroundTransparency = 0.02

            if a0 then
                local a2 = Instance.new'UIGradient'

                a2.Color = a0.Color
                a2.Rotation = tonumber(a0.Rotation) or 90
                a2.Parent = a1
            end
        end
        local function T(a1, a2, a3)
            local a4 = Instance.new'TextLabel'

            a4.BackgroundTransparency = 1
            a4.FontFace = Font.new(aJ, a3 or Enum.FontWeight.SemiBold)
            a4.TextSize = 14
            a4.TextColor3 = aV
            a4.Text = a2
            a4.TextTruncate = Enum.TextTruncate.AtEnd
            a4.Parent = a1

            return a4
        end
        local function w(a1, a2, a3)
            local a4 = Instance.new'TextButton'

            a4.AutoButtonColor = false
            a4.Text = ''
            a4.BorderSizePixel = 0
            a4.BackgroundColor3 = aY
            a4.Position = UDim2.fromOffset(a2, aM)
            a4.Size = UDim2.fromOffset(a3, aN)
            a4.Parent = a1

            c(a4, 8)
            aa.connect(a4.MouseEnter, function()
                a4.BackgroundColor3 = aZ
            end)
            aa.connect(a4.MouseLeave, function()
                a4.BackgroundColor3 = aY
            end)

            return a4
        end

        local a1 = Instance.new'Frame'

        a1.Name = 'Popup'
        a1.Size = UDim2.fromOffset(aK, aL)
        a1.BorderSizePixel = 0
        a1.Active = true

        b(a1)
        c(a1, 11)
        Q(a1, aX, 0.55, 1.2)

        local a2 = (aq[aR] and aq[aR].mode == 'Hold') and 'Hold' or 'Toggle'

        local function Z()
            local a3 = aq[aR]

            if not a3 then
                return '未绑定'
            end
            if a3.mode == 'Always' then
                return '始终'
            end

            return KeyText[a3.key] or tostring(a3.key)
        end

        local a3 = w(a1, aM, aO)
        local a4, a5 = Q(a3, aX, 1, 1.4), T(a3, Z())

        a5.Size = UDim2.fromScale(1, 1)

        local function J()
            a5.Text = Z()
            a5.TextColor3 = aq[aR] and aV or aW
        end

        J()

        local a6 = w(a1, aM * 2 + aO, aP)
        local a7 = T(a6, ModeText[a2] or a2)

        a7.TextXAlignment = Enum.TextXAlignment.Left
        a7.Position = UDim2.fromOffset(9, 0)
        a7.Size = UDim2.new(1, -30, 1, 0)

        local a8 = t(a6)

        if a8 then
            a8.ImageColor3 = aV
        end

        local a9, ba = 24, Instance.new'Frame'

        ba.Position = UDim2.fromOffset(aM * 2 + aO, aL + 4)
        ba.Size = UDim2.fromOffset(aP, (#aQ * a9 + (#aQ - 1) * 2) + 8)
        ba.BorderSizePixel = 0
        ba.Visible = false
        ba.Active = true
        ba.Parent = a1

        b(ba)
        c(ba, 10)
        Q(ba, aX, 0.55, 1.2)

        local bb = {}

        local function s()
            for bc, bd in pairs(bb)do
                local be = bc == a2

                bd.btn.BackgroundColor3 = be and aX or aZ
                bd.btn.BackgroundTransparency = be and 0.8 or bd.hot and 0.4 or 1
                bd.lbl.TextTransparency = be and 0 or 0.4
            end
        end

        for bc, bd in ipairs(aQ)do
            local be = Instance.new'TextButton'

            be.AutoButtonColor = false
            be.Text = ''
            be.BorderSizePixel = 0
            be.Position = UDim2.fromOffset(4, 4 + (bc - 1) * (a9 + 2))
            be.Size = UDim2.new(1, -8, 0, a9)
            be.Parent = ba

            c(be, 7)

            local bf = T(be, ModeText[bd] or bd, Enum.FontWeight.Medium)

            bf.TextXAlignment = Enum.TextXAlignment.Left
            bf.Position = UDim2.fromOffset(8, 0)
            bf.Size = UDim2.new(1, -8, 1, 0)

            local bg = {
                btn = be,
                lbl = bf,
                hot = false,
            }

            bb[bd] = bg

            aa.connect(be.MouseEnter, function()
                bg.hot = true

                s()
            end)
            aa.connect(be.MouseLeave, function()
                bg.hot = false

                s()
            end)
            aa.connect(be.MouseButton1Click, function()
                a2 = bd
                a7.Text = ModeText[bd] or bd
                ba.Visible = false

                if a8 then
                    a8.Rotation = 0
                end

                s()

                local bh = aq[aR]

                if bh and (bh.mode ~= bd and bh.key ~= 'ON') then
                    g(aR, bh.key, bd)
                end
            end)
        end

        s()
        aa.connect(a6.MouseButton1Click, function()
            ba.Visible = not ba.Visible

            if a8 then
                a8.Rotation = ba.Visible and 180 or 0
            end
        end)

        local bc, bd

        local function k()
            aF = false

            if aE then
                aE:Disconnect()

                aE = nil
            end

            a4.Transparency = 1
        end
        local function zT()
            k()

            if bc then
                bc:Disconnect()

                bc = nil
            end
            if bd then
                bd:Disconnect()

                bd = nil
            end
            if au == a1 then
                au = nil
            end

            pcall(function()
                a1:Destroy()
            end)
        end

        aa.connect(a3.MouseButton1Click, function()
            if aF then
                k()
                J()

                return
            end

            ba.Visible = false

            if a8 then
                a8.Rotation = 0
            end

            aF = true
            a5.Text = '...'
            a5.TextColor3 = aV
            a4.Transparency = 0.1

            if aE then
                aE:Disconnect()
            end

            aE = aa.connect(al.InputBegan, function(be)
                local bf = be.UserInputType

                if bf == Enum.UserInputType.Keyboard then
                    if be.KeyCode == Enum.KeyCode.Escape or be.KeyCode == Enum.KeyCode.Backspace then
                        f(aR)
                    else
                        local bg = a(be)

                        if not bg then
                            return
                        end

                        g(aR, bg, a2)
                    end
                elseif bf == Enum.UserInputType.MouseButton2 or bf == Enum.UserInputType.MouseButton3 then
                    g(aR, a(be), a2)
                else
                    return
                end

                k()
                J()
            end)
        end)

        local be = U()

        a1.Parent = be
        au = a1

        local function RT()
            if not (aU.Parent and a1.Parent) then
                zT()

                return
            end

            local bf, bg, bh, bi = be.AbsolutePosition, be.AbsoluteSize, aU.AbsolutePosition, aU.AbsoluteSize
            local bj = (bh.X + bi.X) + 8

            if bj + aK > (bf.X + bg.X) - 4 then
                bj = (bh.X - aK) - 8
            end

            local bk = bh.Y + (bi.Y - aL) / 2

            a1.Position = UDim2.fromOffset(bj - bf.X, bk - bf.Y)
        end

        RT()

        bc = aa.connect(O.RenderStepped, RT)
        bd = aa.connect(al.InputBegan, function(bf)
            if au ~= a1 then
                zT()

                return
            end

            local bg = bf.UserInputType

            if bg ~= Enum.UserInputType.MouseButton1 and bg ~= Enum.UserInputType.MouseButton2 then
                return
            end
            if aF and bg == Enum.UserInputType.MouseButton2 then
                return
            end

            local bh = m()

            if not j(a1, bh) and not j(ba, bh) then
                zT()
            end
        end)
    end

    aa.connect(al.InputBegan, function(aR)
        if aR.UserInputType == Enum.UserInputType.MouseButton3 and (av and not aF) then
            zT(av)
        end
    end)
    aa.connect(al.InputBegan, function(aR, aS)
        if aF or al:GetFocusedTextBox() then
            return
        end
        if aS and aR.UserInputType ~= Enum.UserInputType.Keyboard then
            return
        end

        local aU = a(aR)

        if not aU then
            return
        end

        for aV, aW in pairs(aq)do
            if aW.key == aU and aW.mode ~= 'Always' then
                local aX = ar[aV]

                if aX then
                    if aW.mode == 'Toggle' then
                        if aX.kind == 'toggle' then
                            aX.setState(not aX.isActive())
                        else
                            aX.fire()
                        end

                        B()
                    elseif aW.mode == 'Hold' then
                        at[aV] = true

                        if aX.kind == 'toggle' then
                            aX.setState(true)
                        else
                            aX.fire()
                        end

                        B()
                    end
                end
            end
        end
    end)
    aa.connect(al.InputEnded, function(aR)
        local aS = a(aR)

        if not aS then
            return
        end

        for aU, aV in pairs(aq)do
            if aV.key == aS and (aV.mode == 'Hold' and at[aU]) then
                at[aU] = false

                local aW = ar[aU]

                if aW and aW.kind == 'toggle' then
                    aW.setState(false)
                end

                B()
            end
        end
    end)

    local aR = 0

    aa.connect(O.RenderStepped, function()
        if au and (ad.Closed or ad.Destroyed) then
            if aE then
                aE:Disconnect()

                aE = nil
            end

            pcall(function()
                au:Destroy()
            end)

            au = nil
        end

        for aS, aU in pairs(aq)do
            local aV = ar[aS]

            if aV then
                if aU.mode == 'Always' then
                    if aV.kind == 'toggle' then
                        if aV.isActive and not aV.isActive() then
                            aV.setState(true)
                        end
                    elseif aV.fire then
                        aV.fire()
                    end
                elseif aU.mode == 'Hold' and (at[aS] and (aV.kind == 'button' and aV.fire)) then
                    aV.fire()
                end
            end
        end

        if os.clock() - aR >= 0.3 then
            aR = os.clock()

            B()
        end
    end)

    ak = {}

    function ak.register(aS, aU, aV)
        if type(aU) == 'table' then
            if aV.auto then
                aU.__zbAuto = aS
            elseif aU.__zbAuto and aU.__zbAuto ~= aS then
                local aW = aU.__zbAuto

                aw[aW] = aS
                ar[aW] = nil

                for aX = #as, 1, -1 do
                    if as[aX] == aW then
                        table.remove(as, aX)
                    end
                end
            end
        end

        pcall(function()
            if type(aV.setState) == 'function' and not aV.__zbHooked then
                local _zbOrig = aV.setState
                aV.__zbHooked = true
                aV.setState = function(...)
                    local _zbOk, _zbA, _zbB = pcall(_zbOrig, ...)
                    pcall(function()
                        if _G.ZB and _G.ZB.hotkeys and _G.ActiveFeatures then
                            local _zbOn = aV.isActive and aV.isActive() or false
                            local _zbLabel = aV.title or aS
                            if _zbOn then
                                _G.ActiveFeatures.Enable(aS, nil, 'toggle', _zbLabel)
                                if _G.ZB.notifyOnToggle and _G.DynamicIsland then
                                    pcall(_G.DynamicIsland.Notify,
                                        (_G.ActiveFeatures.Prefix and _G.ActiveFeatures.Prefix(_zbLabel) or _zbLabel) .. ' 已开启', 1.6)
                                end
                            else
                                _G.ActiveFeatures.Disable(aS)
                            end
                        end
                    end)
                    if not _zbOk then
                        return nil
                    end
                    return _zbA, _zbB
                end
            end
        end)
        ar[aS] = {
            frame = aU and aU.ElementFrame,
            kind = aV.kind,
            setState = aV.setState,
            isActive = aV.isActive,
            fire = aV.fire,
            title = aV.title or aS,
        }
        as[#as + 1] = aS

        if aU and aU.ElementFrame then
            local aW = aU.ElementFrame

            aa.connect(aW.MouseEnter, function()
                av = aw[aS] or aS
            end)
            aa.connect(aW.MouseLeave, function()
                if av == aS or av == aw[aS] then
                    av = nil
                end
            end)
        end
    end
    function ak.loadBinds()
        local aS = {}

        pcall(function()
            local aU = af or ae

            if aU then
                local aV = aU:Get'zamlBinds'

                if aV and aV ~= '' then
                    local aW = ao:JSONDecode(aV)

                    if type(aW) == 'table' then
                        aS = aW
                    end
                end
            end
        end)

        aq = aS

        table.clear(at)

        for aU, aV in pairs(aq)do
            if aV.mode == 'Always' then
                local aW = ar[aU]

                if aW and (aW.kind == 'toggle' and aW.setState) then
                    aW.setState(true)
                end
            end
        end

        B()
    end
    function ak.refresh()
        B()
    end
    function ak.saveBinds(aS)
        s(aS)
    end

    -- 供「功能列表」页使用：读取功能 / 修改按键 / 开关功能
    function ak.get(aS)
        local aU = ar[aS]

        if not aU then
            return nil
        end

        local aV = aq[aS]

        return {
            id = aS,
            title = aU.title or aS,
            kind = aU.kind,
            key = aV and aV.key or nil,
            mode = aV and aV.mode or 'Toggle',
            active = aU.isActive and aU.isActive() or false,
        }
    end
    function ak.list()
        local aS, aU = {}, {}

        for _, aV in ipairs(as)do
            -- 只列主功能；auto: 开头的是每个设置项自动注册的键位，
            -- 那些仍然可以在对应设置项上中键绑定，不铺进功能列表。
            if ar[aV] and not aU[aV] and not tostring(aV):match('^auto:') then
                aU[aV] = true

                local aW = ak.get(aV)

                if aW then
                    aS[#aS + 1] = aW
                end
            end
        end

        return aS
    end
    function ak.edit(aS, aU)
        if ar[aS] then
            -- 延后一帧，避免按钮的本次点击被弹窗的「点外面关闭」逻辑吃掉
            task.defer(function()
                if ar[aS] then
                    zT(aS, aU)
                end
            end)
        end
    end
    function ak.setMode(aS, aU)
        local aV = aq[aS]

        if not (aV and (aV.key and aV.key ~= 'ON' and (aU == 'Toggle' or aU == 'Hold' or aU == 'Always'))) then
            return false
        end

        g(aS, aV.key, aU)

        return true
    end
    function ak.clear(aS)
        f(aS)
    end
    function ak.toggle(aS)
        local aU = ar[aS]

        if not aU then
            return false
        end
        if aU.kind == 'toggle' and aU.setState then
            aU.setState(not (aU.isActive and aU.isActive() or false))
        elseif aU.fire then
            aU.fire()
        else
            return false
        end

        return true
    end
    function ak.isActive(aS)
        local aU = ar[aS]

        return aU ~= nil and (aU.isActive and aU.isActive() or false) or false
    end
    pcall(function()
        _G.__zbFeatureApi = ak
    end)
end)()

do
    local al, am, an, ao, ap, aq, ar, as = game:GetService'UserInputService', game:GetService'TextService', game:GetService'HttpService', {
        'Toggle',
        'Slider',
        'Dropdown',
        'Colorpicker',
        'Input',
        'Button',
        'Keybind',
        'Section',
        'Paragraph',
        'Divider',
        'Space',
        'Code',
        'Image',
    }, {
        Toggle = true,
        Slider = true,
        Dropdown = true,
        Colorpicker = true,
        Input = true,
        Button = true,
        Keybind = true,
    }, {
        Toggle = 1,
        Button = 1,
        Slider = 1.5,
        Dropdown = 1.2,
        Colorpicker = 1,
        Input = 1.2,
        Keybind = 1,
        Section = 1,
        Paragraph = 2,
    }, 440, ad.UIElements and ad.UIElements.Main
    local at, au = as and as:FindFirstAncestorOfClass'ScreenGui', Instance.new'Frame'

    au.Name = 'ZamlbloxTip'
    au.BackgroundColor3 = Color3.fromRGB(13, 13, 17)
    au.BackgroundTransparency = 0.04
    au.BorderSizePixel = 0
    au.Visible = false
    au.ZIndex = 100000
    au.Parent = at;
    (Instance.new('UICorner', au)).CornerRadius = UDim.new(0, 6)

    local av = Instance.new('UIStroke', au)

    av.Color = Color3.new(1, 1, 1)
    av.Transparency = 0.8

    local aw = Instance.new'TextLabel'

    aw.BackgroundTransparency = 1
    aw.Position = UDim2.fromOffset(8, 6)
    aw.Font = Enum.Font.GothamMedium
    aw.TextSize = 13
    aw.TextColor3 = Color3.fromRGB(230, 230, 235)
    aw.TextWrapped = true
    aw.TextXAlignment = Enum.TextXAlignment.Left
    aw.TextYAlignment = Enum.TextYAlignment.Top
    aw.ZIndex = 100001
    aw.Parent = au

    aa.onUnload(function()
        au:Destroy()
    end)

    local ax

    local function Q(ay, az)
        ax = ay

        local aA = am:GetTextSize(az, 13, Enum.Font.GothamMedium, Vector2.new(260, 1000))

        aw.Text = az
        aw.Size = UDim2.fromOffset(aA.X + 2, aA.Y + 2)
        au.Size = UDim2.fromOffset(aA.X + 18, aA.Y + 14)
        au.Visible = true
    end
    local function b(ay)
        if ax == ay then
            ax = nil
            au.Visible = false
        end
    end

    aa.connect(O.RenderStepped, function()
        if not au.Visible then
            return
        end
        if not (ax and ax:IsDescendantOf(game)) or ad.Closed then
            ax, au.Visible = nil, false

            return
        end

        local ay, az, aA, aB = al:GetMouseLocation(), at and at.AbsolutePosition or Vector2.new(0, 0), (at and at.IgnoreGuiInset) and Vector2.new(0, 0) or (game:GetService'GuiService'):GetGuiInset(), workspace.CurrentCamera.ViewportSize
        local aC, aD = math.min(ay.X + 14, (aB.X - au.AbsoluteSize.X) - 4), math.min(ay.Y + 16, (aB.Y - au.AbsoluteSize.Y) - 4)

        au.Position = UDim2.fromOffset((aC - az.X) - aA.X, (aD - az.Y) - aA.Y)
    end)

    local function a(ay, az)
        local aA = ay:FindFirstChild('TitleFrame', true)
        local aB = aA and aA:FindFirstChild'TitleFrame'
        local aC = aB and aB:FindFirstChildOfClass'TextLabel'

        if not aC then
            return false
        end

        local aD = Instance.new'UIPadding'

        aD.PaddingLeft = UDim.new(0, 22)
        aD.Parent = aC

        local aE = Instance.new'TextLabel'

        aE.Name = 'Info'
        aE.Size = UDim2.fromOffset(15, 15)
        aE.Position = UDim2.fromOffset(-22, 1)
        aE.BackgroundTransparency = 1
        aE.Font = Enum.Font.GothamBold
        aE.TextSize = 11
        aE.Text = 'i'
        aE.TextColor3 = aC.TextColor3
        aE.TextTransparency = 0.25
        aE.Active = true
        aE.ZIndex = aC.ZIndex + 1
        aE.Parent = aC;
        (Instance.new('UICorner', aE)).CornerRadius = UDim.new(1, 0)

        local aF = Instance.new('UIStroke', aE)

        aF.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
        aF.Thickness = 1.2
        aF.Color = aC.TextColor3
        aF.Transparency = 0.45

        aa.connect(aC:GetPropertyChangedSignal'TextColor3', function()
            aE.TextColor3, aF.Color = aC.TextColor3, aC.TextColor3
        end)
        aa.connect(aE.MouseEnter, function()
            aE.TextTransparency, aF.Transparency = 0, 0.1

            Q(aE, az)
        end)
        aa.connect(aE.MouseLeave, function()
            aE.TextTransparency, aF.Transparency = 0.25, 0.45

            b(aE)
        end)

        return true
    end

    local ay = {}

    function ak.shapeTab(az, aA)
        if type(az) ~= 'table' or ay[az] then
            return az
        end

        local aB = {
            col = 1,
            weight = {0, 0},
        }

        ay[az] = aB

        local function M()
            if aB.cols then
                return aB.cols
            end

            local aC = az.UIElements and az.UIElements.ContainerFrame

            if not aC then
                return nil
            end

            local aD = aC:FindFirstChildOfClass'UIListLayout'

            if not aD then
                return nil
            end

            local aE, aF = aD.Padding, Instance.new'Frame'

            aF.Name = 'ZbColumns'
            aF.BackgroundTransparency = 1
            aF.Size = UDim2.new(1, 0, 0, 0)
            aF.AutomaticSize = Enum.AutomaticSize.Y
            aF.LayoutOrder = -1
            aF.Parent = aC

            local aG = Instance.new'UIListLayout'

            aG.FillDirection = Enum.FillDirection.Horizontal
            aG.SortOrder = Enum.SortOrder.LayoutOrder
            aG.Padding = UDim.new(0, 10)
            aG.Parent = aF

            local aH = {}

            for aI = 1, 2, 1 do
                local aJ = Instance.new'Frame'

                aJ.Name = 'Column' .. aI
                aJ.BackgroundTransparency = 1
                aJ.AutomaticSize = Enum.AutomaticSize.Y
                aJ.LayoutOrder = aI
                aJ.Parent = aF

                local aK = Instance.new'UIListLayout'

                aK.SortOrder = Enum.SortOrder.LayoutOrder
                aK.Padding = aE
                aK.Parent = aJ
                aH[aI] = aJ
            end

            local aI

            local function P()
                local aJ = aC.AbsoluteSize.X < ar

                if aJ == aI then
                    return
                end

                aI = aJ
                aG.FillDirection = aJ and Enum.FillDirection.Vertical or Enum.FillDirection.Horizontal

                for aK = 1, 2, 1 do
                    aH[aK].Size = aJ and UDim2.new(1, 0, 0, 0) or UDim2.new(0.5, 
-5, 0, 0)
                end
            end

            P()
            aa.connect(aC:GetPropertyChangedSignal'AbsoluteSize', P)

            aB.cols = aH

            return aH
        end

        for aC, aD in ipairs(ao)do
            local aE = az[aD]

            if type(aE) == 'function' then
                az[aD] = function(aF, aG, ...)
                    local aH, aI = type(aG) == 'table', nil

                    if aH and (ap[aD] and (type(aG.Desc) == 'string' and aG.Desc ~= '')) then
                        aI = aG.Desc
                        aG.Desc = nil
                    end

                    local aJ, aK = false, aH and aG.Callback or nil

                    if aH and aD == 'Toggle' then
                        aJ = aG.Value == true
                        aG.Callback = function(aL, ...)
                            aJ = aL == true

                            if aK then
                                return aK(aL, ...)
                            end
                        end
                    end

                    local aL = aE(aF, aG, ...)
                    local aM = type(aL) == 'table' and aL.ElementFrame

                    aa.breathe()

                    if typeof(aM) ~= 'Instance' then
                        return aL
                    end

                    local aN = M()

                    if aN then
                        if aD == 'Section' then
                            aB.col = aB.weight[2] < aB.weight[1] and 2 or 1
                        end

                        aB.weight[aB.col] = aB.weight[aB.col] + (aq[aD] or 1)
                        aM.Parent = aN[aB.col]
                    end
                    if aI and not a(aM, aI) then
                        pcall(function()
                            aL:SetDesc(aI)
                        end)
                    end
                    if aD == 'Colorpicker' and (aH and (type(aK) == 'function' and type(aL.Update) == 'function')) then
                        local aO = aL.Update

                        aL.Update = function(aP, aQ, aR, ...)
                            local aS = aO(aP, aQ, aR, ...)

                            if typeof(aQ) == 'Color3' then
                                pcall(aK, aQ, aR)
                            end

                            return aS
                        end
                    end
                    if aH and (type(aG.Title) == 'string' and (aD == 'Toggle' or aD == 'Button')) then
                        local aO = 'auto:' .. (type(aG.Flag) == 'string' and aG.Flag or tostring(aA) .. ('/' .. aG.Title))

                        if aD == 'Toggle' then
                            ak.register(aO, aL, {
                                auto = true,
                                kind = 'toggle',
                                title = aG.Title,
                                isActive = function()
                                    return aJ
                                end,
                                setState = function(aP)
                                    pcall(function()
                                        aL:Set(aP)
                                    end)

                                    if aJ ~= aP then
                                        aG.Callback(aP)
                                    end
                                end,
                            })
                        elseif type(aK) == 'function' then
                            ak.register(aO, aL, {
                                auto = true,
                                kind = 'button',
                                title = aG.Title,
                                fire = function()
                                    aK()
                                end,
                            })
                        end
                    end

                    return aL
                end
            end
        end

        return az
    end

    aa.building = true
    aa.lastBreath = os.clock()

    function aa.breathe()
        if not aa.building or os.clock() - aa.lastBreath < 0.005 or not coroutine.isyieldable() then
            return
        end

        task.wait()

        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end

        aa.lastBreath = os.clock()
    end

    do
        local az

        pcall(function()
            az = require(L.Controllers.CameraController)
        end)

        local aA = false

        local function x(aB)
            if aB == aA then
                return
            end

            aA = aB

            if az and type(az.setForceLockOverride) == 'function' then
                pcall(az.setForceLockOverride, 'zaml', aB)
            else
                pcall(function()
                    al.MouseBehavior = aB and Enum.MouseBehavior.Default or Enum.MouseBehavior.LockCenter
                    al.MouseIconEnabled = aB
                end)
            end
        end

        aa.connect(O.RenderStepped, function()
            local aB = not aa.unloaded and (not ad.Closed and (not ad.Destroyed and (as ~= nil and as.Visible)))

            if aB and (aA and (al.MouseBehavior ~= Enum.MouseBehavior.Default or not al.MouseIconEnabled)) then
                aA = false
            end

            x(aB)
        end)
        aa.onUnload(function()
            x(false)
        end)

        if as then
            local aB = Instance.new'TextButton'

            aB.Name = 'ZamlbloxModal'
            aB.Size = UDim2.fromOffset(0, 0)
            aB.BackgroundTransparency = 1
            aB.Text = ''
            aB.Modal = true
            aB.Parent = as
        end
    end

    local az = ad.Tab

    ad.Tab = function(aA, aB, ...)
        local aC = az(aA, aB, ...)

        return ak.shapeTab(aC, type(aB) == 'table' and aB.Title or '?')
    end

    local aA

    if as then
        for aB, aC in ipairs(as:GetDescendants())do
            if aC:IsA'ImageLabel' and aC.Image == 'rbxassetid://120997033468887' then
                aA = aC.Parent

                break
            end
        end
    end
    if aA then
        pcall(function()
            ad:IsResizable(false)
        end)

        local aB, aC, aD = 420, 260, nil

        aa.connect(aA.InputBegan, function(aE)
            if aE.UserInputType ~= Enum.UserInputType.MouseButton1 or aD then
                return
            end

            aD = {
                mouse = al:GetMouseLocation(),
                w = as.Size.X.Offset,
                h = as.Size.Y.Offset,
                pos = as.Position,
                frozen = {},
            }

            local aF = ad.UIElements.MainBar

            if aF then
                for aG, aH in ipairs(aF:GetChildren())do
                    if aH:IsA'Frame' and not aH.Visible then
                        aD.frozen[aH] = aH.Size
                        aH.Size = UDim2.fromOffset(aH.AbsoluteSize.X, aH.AbsoluteSize.Y)
                    end
                end
            end
        end)
        aa.connect(O.RenderStepped, function()
            if not aD then
                return
            end

            local aE = al:GetMouseLocation()

            if aE == aD.last then
                return
            end

            aD.last = aE

            local aF = workspace.CurrentCamera.ViewportSize
            local aG, aH = math.clamp(aD.w + (aE.X - aD.mouse.X), aB, math.max(aB, aF.X)), math.clamp(aD.h + (aE.Y - aD.mouse.Y), aC, math.max(aC, aF.Y))

            as.Size = UDim2.fromOffset(aG, aH)
            as.Position = aD.pos + UDim2.fromOffset((aG - aD.w) / 2, (aH - aD.h) / 2)
            ad.Size = as.Size
        end)
        aa.connect(al.InputEnded, function(aE)
            if aE.UserInputType ~= Enum.UserInputType.MouseButton1 or not aD then
                return
            end

            for aF, aG in pairs(aD.frozen)do
                pcall(function()
                    aF.Size = aG
                end)
            end

            aD = nil

            pcall(function()
                if isfolder and (makefolder and not isfolder'zaml/bloxstrike') then
                    if not isfolder'zaml' then
                        makefolder'zaml'
                    end

                    makefolder'zaml/bloxstrike'
                end

                writefile('zaml/bloxstrike/window.json', an:JSONEncode{
                    w = as.Size.X.Offset,
                    h = as.Size.Y.Offset,
                })
            end)
        end)
    end
end

local al, am = hookfunction, {}

local function Q(an, ao)
    if isfunctionhooked and (restorefunction and isfunctionhooked(an)) then
        pcall(restorefunction, an)
    end

    am[#am + 1] = an

    return al(an, ao)
end

aa.onUnload(function()
    if not restorefunction then
        return
    end

    for an, ao in ipairs(am)do
        pcall(restorefunction, ao)
    end
end)

do
    local an = require(L.Components.Weapon.Classes.Bullet)

    if isfunctionhooked and (restorefunction and isfunctionhooked(an._performRaycast)) then
        pcall(restorefunction, an._performRaycast)
    end
end

local an, ao, ap, aq, ar, as, at, au, av, aw, ax = game:GetService'UserInputService', game:GetService'ContextActionService', game:GetService'TweenService', game:GetService'SoundService', game:GetService'HttpService', game:GetService'Debris', workspace.CurrentCamera, require(L.Controllers.CharacterController), require(L.Controllers.CameraController), require(L.Controllers.InventoryController), require(L.Classes.Character)

local function p()
    local ay, az = pcall(debug.getupvalue, aw.getInventorySlot, 1)

    if ay and type(az) == 'table' then
        return rawget(az, 'CurrentEquipped')
    end

    return nil
end

local ay, az, aA, aB, aC, aD = require(L.MovementV2.Simulation.Config), require(L.Database.Components.Libraries.Skins), require(L.Classes.WeaponComponent.Classes.Viewmodel), L.Database.Custom.Weapons, {
    bhop = false,
    strafe = false,
    alignDeg = 6,
    strafeMode = 'Rage',
    fastTurn = true,
    landBrake = false,
    longJump = false,
    boostJump = false,
    duckTicks = 12,
    noSpeedPenalty = false,
    speed = false,
    speedLimit = 25,
    silentAim = false,
    fov = 120,
    showFov = true,
    fovColor = Color3.fromRGB(255, 255, 255),
    aimPart = 'Head',
    wallCheck = true,
    teamCheck = true,
    minDmg = 20,
    minDmgOverride = false,
    minDmgOverrideValue = 5,
    noSpread = false,
    noRecoil = false,
    rage = false,
    rageAutoFire = true,
    rageAutowall = true,
    rageHitbox = 'Head',
    rageMaxDist = math.huge,
    rapidFire = false,
    rapidMult = 2,
    rapidUnlimited = false,
    wallbang = false,
    penMod = false,
    penValue = 10,
    originOn = false,
    originX = 0,
    originY = 0,
    originZ = 0,
    originMarker = true,
    backtrack = false,
    backtrackMs = 200,
    forwardTrack = false,
    forwardMs = 100,
    wallLimit = false,
    maxWalls = 1,
    bulletTp = false,
    bulletTpDist = 2,
    tapKill = false,
    maxTaps = 3,
    revolverAlt = true,
    doubleTap = false,
    rageRemote = true,
    killAll = false,
    killAllDelay = 0.1,
    loopKill = false,
    loopTarget = nil,
    knifeKillAll = false,
    knifeReach = 3,
    killAllWaitRound = true,
    killAllLeadMs = 100,
    rageTargetMode = 'Distance',
    preferBodyLethal = true,
    forceBody = false,
    predictMs = 0,
    rageMulti = false,
    rageSticky = false,
    rageScanHz = 30,
    missAdapt = false,
    missesToBody = 2,
    ignoreFriends = false,
    rageIndicator = false,
    aaBase = 'View',
    aaManual = nil,
    aa = false,
    aaYaw = 'Backwards',
    aaSpin = 30,
    aaJitter = 60,
    aaJitterDelay = 1,
    aaPitch = 'Down',
    aaOffShot = true,
    autoReload = false,
    instaReload = false,
    reloadSpeed = 3,
    reloadAt = 1,
    remoteReload = false,
    esp = false,
    espEnemyColor = Color3.fromRGB(255, 60, 60),
    espTeam = false,
    espTeamColor = Color3.fromRGB(60, 160, 255),
    espFill = 0.6,
    espNames = true,
    espDistance = true,
    espChams = true,
    espChamsOccluded = false,
    espBox = false,
    espBoxStyle = 'Corner',
    espBoxFill = false,
    espHealth = false,
    espHealthText = true,
    espArmor = false,
    espWeapon = false,
    espSkeleton = false,
    espHeadDot = false,
    espSnap = false,
    espSnapFrom = 'Bottom',
    espArrows = false,
    espArrowRadius = 220,
    espArrowSize = 14,
    espVisCheck = false,
    espVisColor = Color3.fromRGB(90, 255, 120),
    espMaxDist = 3000,
    espTextSize = 12,
    espFlags = false,
    espDormant = false,
    espDormantTime = 4,
    espFade = 0.35,
    espChamsMode = 'Glow',
    espColorMode = 'Enemy / Teammate',
    espTColor = Color3.fromRGB(255, 170, 60),
    espCTColor = Color3.fromRGB(80, 150, 255),
    scopeStyle = 'Line',
    scopeColor = Color3.fromRGB(255, 255, 255),
    scopeLen = 60,
    scopeGap = 12,
    scopeThick = 1,
    xhair = false,
    xhairColor = Color3.fromRGB(0, 255, 140),
    xhairLen = 6,
    xhairGap = 4,
    xhairThick = 2,
    xhairOutline = true,
    xhairT = false,
    hitMarker = false,
    hitMarkerColor = Color3.fromRGB(255, 255, 255),
    hitMarkerKill = Color3.fromRGB(255, 70, 90),
    hitMarkerTime = 0.45,
    hitMarkerWhere = 'Crosshair',
    hitMarkerAnim = 'Fade',
    hitMarkerSize = 10,
    hitMarkerShape = 'X',
    hitMarkerThick = 2,
    hitMarkerGap = 4,
    hitMarkerOutline = true,
    hitMarkerKillScale = 1.4,
    hitMarkerRise = 0,
    hitMarkerDamage = false,
    dmgNumbers = false,
    dmgColor = Color3.fromRGB(255, 220, 90),
    killFx = false,
    killFxColor = Color3.fromRGB(255, 70, 120),
    dot = false,
    dotColor = Color3.fromRGB(255, 255, 255),
    dotSize = 4,
    tracer = false,
    tracerWidth = 0.06,
    tracerLife = 1,
    impact = false,
    hitSound = false,
    hitSoundId = '3744371342',
    hitVol = 0.6,
    hitLogs = true,
    hitLogOnlyLocal = false,
    hitLogShowHits = true,
    hitLogTextSize = 14,
    hitLogLineGap = 1,
    hitLogMax = 5,
    hitLogDuration = 5,
    hitLogScale = 0.78,
    killSound = false,
    killSoundId = '3744371342',
    killVol = 1,
    skins = false,
    float = 0.001,
    statTrak = true,
    statTrakCount = 1337,
    knife = nil,
    knifeSkin = nil,
    glove = nil,
    gloveSkin = nil,
}, Color3.fromRGB(255, 80, 200)

aC.tracerStyle, aC.tracerFrom, aC.tracerRainbow, aC.tracerOnlyHits = 'Line', 'Gun', false, false
aC.impactSize, aC.impactGlow = 0.35, false

local aE = Color3.fromRGB(255, 255, 255)

local function f() end

local aF, aG, aH = nil, nil, {
    active = false,
    eye = nil,
    sentYaw = nil,
    sentPitch = nil,
}

local function U()
    return aH.active and aH.eye or at.CFrame
end
local function D(aI)
    return (aI + math.pi) % (2 * math.pi) - math.pi
end
local function m()
    return _:GetAttribute'IsPlayerChatting' or an:GetFocusedTextBox() ~= nil
end
local function j()
    local aI = workspace:GetAttribute'ServerGamemode'

    if aI == 'Casual' or aI == 'Deathmatch' then
        return ay.CasualDeathmatch or ay.Default
    elseif aI == 'Surf' then
        return ay.Surf or ay.Default
    end

    return ay.Competitive or ay.Default
end

do
    local aI, aJ = pcall(require, L.Components.Common.Participants)

    if not aI or type(aJ) ~= 'table' or type(aJ.GetAll) ~= 'function' then
        aJ = nil
    end

    local aK = getthreadidentity or syn and syn.get_thread_identity

    local function z(aL, ...)
        local aM, aN, aO = aK and aK(), pcall(aL, ...)

        if aM and setthreadidentity then
            pcall(setthreadidentity, aM)
        end

        return aN, aO
    end

    local aL = {}

    local function R(aM)
        local aN = aL[aM]

        if aN then
            return aN
        end

        aN = setmetatable({
            IsBot = true,
            UserId = 0,
        }, {
            __index = function(aO, aP)
                if aP == 'Character' then
                    local aQ, aR = z(aJ.Character, aM)

                    return aQ and aR or nil
                elseif aP == 'Name' or aP == 'DisplayName' then
                    local aQ, aR = z(aJ.Name, aM)

                    return (aQ and type(aR) == 'string') and aR or aM.Name
                elseif aP == 'Parent' then
                    return aM.Parent
                end

                return nil
            end,
        })

        function aN.GetAttribute(aO, aP)
            local aQ = aM:GetAttribute(aP)

            if aQ == nil then
                local aR, aS = z(aJ.Character, aM)

                if aR and aS then
                    aQ = aS:GetAttribute(aP)
                end
            end

            return aQ
        end

        aL[aM] = aN

        return aN
    end

    local aM, aN = (-1)

    function aa.entities()
        local aO = os.clock()

        if aN and aO - aM < 0.2 then
            return aN
        end

        aM = aO

        local aP, aQ, aR = nil, false

        if aJ then
            aQ, aR = z(aJ.GetAll)
        end
        if aQ and type(aR) == 'table' then
            aP = {}

            for aS, aU in pairs(aR)do
                if typeof(aU) == 'Instance' then
                    aP[#aP + 1] = aU:IsA'Player' and aU or R(aU)
                end
            end
        else
            aP = aa.entities()
        end

        for aS in pairs(aL)do
            if aS.Parent == nil then
                aL[aS] = nil
            end
        end

        if workspace:FindFirstChild'HordeShells' then
            aP = table.clone(aP)

            for aS, aU in ipairs(aa.liveShells())do
                aP[#aP + 1] = aa.zombie(aU)
            end
        end

        aN = aP

        return aP
    end

    local aO

    pcall(function()
        aO = require(L.Controllers.HordeController)
    end)

    function aa.liveShells()
        local aP = {}

        if aO and type(aO.GetLiveShells) == 'function' then
            local aQ, aR = z(aO.GetLiveShells)

            if aQ and type(aR) == 'table' then
                for aS, aU in pairs(aR)do
                    if typeof(aU) == 'Instance' and (aU.Parent and aU:FindFirstChild'Head') then
                        aP[#aP + 1] = aU
                    end
                end

                return aP
            end
        end

        local aQ = workspace:FindFirstChild'HordeShells'

        for aR, aS in ipairs(aQ and aQ:GetChildren() or {})do
            if aS:IsA'Model' and (aS:GetAttribute'HordeId' ~= nil and (not aS:GetAttribute'Ragdolled' and aS:FindFirstChild'Head')) then
                aP[#aP + 1] = aS
            end
        end

        return aP
    end

    local aP = setmetatable({}, {
        __mode = 'k',
    })

    function aa.zombie(aQ)
        local aR = aP[aQ]

        if aR then
            return aR
        end

        aR = {
            IsZombie = true,
            IsBot = true,
            UserId = 0,
            Name = 'zombie',
            DisplayName = 'zombie',
            Character = aQ,
            Parent = aQ.Parent,
        }

        function aR.GetAttribute(aS, aU)
            return aQ:GetAttribute(aU)
        end

        aP[aQ] = aR

        return aR
    end
    function aa.ownerOf(aQ)
        if not aQ then
            return nil
        end

        for aR, aS in ipairs(aa.entities())do
            if aS.Character == aQ then
                return aS
            end
        end

        return nil
    end
    function aa.byName(aQ)
        for aR, aS in ipairs(aa.entities())do
            if aS.Name == aQ then
                return aS
            end
        end

        return nil
    end
end

local function k(aI)
    if type(aI) == 'table' and aI.IsZombie then
        return false
    end
    if workspace:FindFirstChild'HordeShells' then
        return true
    end
    if workspace:GetAttribute'Gamemode' == 'Deathmatch' then
        return false
    end

    local aJ = _:GetAttribute'Team'

    return aJ ~= nil and aI:GetAttribute'Team' == aJ
end
local function h(aI)
    if aI == _ then
        return false
    end
    if type(aI) == 'table' and aI.IsZombie then
        return true
    end
    if workspace:FindFirstChild'HordeShells' then
        return false
    end
    if not aC.teamCheck then
        return true
    end
    if workspace:GetAttribute'Gamemode' == 'Deathmatch' then
        return true
    end

    local aJ = aI:GetAttribute'Team'

    return (aJ == 'Terrorists' or aJ == 'Counter-Terrorists') and aJ ~= _:GetAttribute'Team'
end
local function F(aI, aJ)
    local aK = aI.Character

    if not aK or aK:GetAttribute'Dead' or aK:GetAttribute'Ragdolled' then
        return nil
    end

    local aL = aK:GetAttribute'Health'

    if type(aL) == 'number' and aL <= 0 then
        return nil
    end
    if not aK:IsDescendantOf(workspace) then
        return nil
    end
    if not aK:FindFirstChild(aJ or 'Head') then
        return nil
    end

    return aK
end
local function t(aI)
    if aI == nil then
        return false
    end
    if aI:GetAttribute'Invincible' == true then
        return true
    end

    local aJ = aa.ownerOf(aI)

    return aJ ~= nil and aJ:GetAttribute'Invincible' == true
end

local aI, aJ = {}, setmetatable({}, {
    __mode = 'k',
})

local function dT(aK)
    if aK == _ or aJ[aK] ~= nil then
        return
    end

    aJ[aK] = false

    task.spawn(function()
        local aL, aM = pcall(_.IsFriendsWith, _, aK.UserId)

        aJ[aK] = aL and aM == true
    end)
end

for aK, aL in ipairs(u:GetPlayers())do
    dT(aL)
end

aa.connect(u.PlayerAdded, dT)

local function ET(aK)
    if not h(aK) or aI[aK.Name] then
        return false
    end
    if aC.ignoreFriends and aJ[aK] then
        return false
    end

    return true
end

local aK = setmetatable({}, {
    __mode = 'k',
})

local function MT(aL)
    for aM, aN in ipairs(aa.entities())do
        local aO = aN.Character

        if aO and aL:IsDescendantOf(aO) then
            return aN
        end
    end

    return nil
end
local function AT(aL)
    aL = tostring(aL or '')

    if aL:find'^rbxassetid://' then
        return aL
    end

    local aM = aL:match'%d+'

    return aM and 'rbxassetid://' .. aM or nil
end
local function zT(aL, aM)
    local aN = AT(aL)

    if not aN then
        return
    end

    local aO = Instance.new'Sound'

    aO.SoundId = aN
    aO.Volume = aM or 1
    aO.Parent = aq

    aO:Play()
    as:AddItem(aO, 6)
end

local aL = Instance.new'ScreenGui'

aL.Name = 'ZamlbloxOverlay'
aL.IgnoreGuiInset = true
aL.ResetOnSpawn = false
aL.DisplayOrder = 999
aL.Parent = gethui and gethui() or _:WaitForChild'PlayerGui'

aa.onUnload(function()
    aL:Destroy()
end)

local aM = Instance.new'Frame'

aM.AnchorPoint = Vector2.new(0.5, 0.5)
aM.Position = UDim2.fromScale(0.5, 0.5)
aM.BackgroundTransparency = 1
aM.Visible = false
aM.Parent = aL;
(Instance.new('UICorner', aM)).CornerRadius = UDim.new(1, 0)

local aN = Instance.new('UIStroke', aM)

aN.Transparency = 0.35
aN.Thickness = 1

local aO = Instance.new'Frame'

aO.AnchorPoint = Vector2.new(0.5, 0.5)
aO.Position = UDim2.fromScale(0.5, 0.5)
aO.BorderSizePixel = 0
aO.Visible = false
aO.Parent = aL;
(Instance.new('UICorner', aO)).CornerRadius = UDim.new(1, 0)

local aP = Instance.new('UIStroke', aO)

aP.Color = Color3.new(0, 0, 0)
aP.Thickness = 1

aa.connect(O.RenderStepped, function()
    aM.Visible = aC.silentAim and aC.showFov
    aM.Size = UDim2.fromOffset(aC.fov * 2, aC.fov * 2)
    aN.Color = aC.fovColor

    local aQ = p()

    aO.Visible = aC.dot and not (aQ and aQ.IsAiming)
    aO.Size = UDim2.fromOffset(aC.dotSize, aC.dotSize)
    aO.BackgroundColor3 = aC.dotColor
end)

local aQ, aR = 'ZamlbloxBhop', false

local function vT(aS)
    aC.bhop = aS

    if aS then
        ao:BindActionAtPriority(aQ, function(aU, aV)
            if aV == Enum.UserInputState.Begin then
                aR = true
            elseif aV == Enum.UserInputState.End or aV == Enum.UserInputState.Cancel then
                aR = false
            end

            return Enum.ContextActionResult.Sink
        end, false, Enum.ContextActionPriority.High.Value + 1000, Enum.KeyCode.Space)
    else
        pcall(function()
            ao:UnbindAction(aQ)
        end)

        aR = false
    end
end

aa.onUnload(function()
    pcall(function()
        ao:UnbindAction(aQ)
    end)
end)

do
    local aS, aU, aV, aW, aX, aY, aZ, a_, a0, a1 = 64, 2, 1, false, 0, false, false, 0, 0, nil

    local function v(a2, a3, a4)
        local a5, a6 = aC.speed, a1 and D(a3.LookYaw - a1) or 0

        a1 = a3.LookYaw

        if not (aC.strafe or a5) or a2.OnGround or m() then
            return
        end
        if not a5 and not an:IsKeyDown(Enum.KeyCode.Space) then
            return
        end
        if not a5 and aC.strafeMode == 'Legit' then
            if math.abs(a6) < 0.002 then
                return
            end

            a3.Move = Vector2.new(a6 > 0 and -1 or 1, 0)

            return
        end

        local a7, a8 = (an:IsKeyDown(Enum.KeyCode.D) and 1 or 0) - (an:IsKeyDown(Enum.KeyCode.A) and 1 or 0), (an:IsKeyDown(Enum.KeyCode.S) and 1 or 0) - (an:IsKeyDown(Enum.KeyCode.W) and 1 or 0)

        if a7 == 0 and a8 == 0 then
            if not a5 then
                return
            end

            a8 = -1
        end
        if type(a4) ~= 'table' then
            a4 = nil
        end

        local a9 = (a4 and typeof(a4.Velocity) == 'Vector3') and a4.Velocity or a2.GlobalVelocity
        local ba = (Vector2.new(a9.X, a9.Z)).Magnitude

        if ba < aU then
            return
        end
        if a5 and ba >= aC.speedLimit then
            a3.Move = Vector2.zero

            return
        end

        local bb, bc = D(a3.LookYaw + math.atan2(-a7, -a8)), math.atan2(-a9.X, -a9.Z)
        local bd, be = D(bb - bc), nil
        local bf = math.abs(bd) > math.rad(aC.alignDeg)

        if bf then
            be = bd > 0 and 1 or -1
        else
            aV = -aV
            be = aV
        end

        local bg = j()
        local bh = bg.MaxSpeed

        if a4 and type(a4.BaseMoveSpeed) == 'number' then
            bh = math.clamp(a4.BaseMoveSpeed, 0, bg.MaxBaseMoveSpeed or a4.BaseMoveSpeed)
        end

        local bi = 1

        if a4 and type(a4.Stamina) == 'number' then
            local bj = math.max(bg.StaminaMax or 100, 1)

            bi = math.clamp((a4.Stamina + (bg.StaminaRecoveryRate or 0) / aS) / bj, 0, 1)
        end

        local bj = 1

        if a4 and (type(a4.DuckAmount) == 'number' and type(bg.CrouchModifier) == 'number') then
            bj = 1 + (bg.CrouchModifier - 1) * math.clamp(a4.DuckAmount, 0, 1)
        end

        local bk, bl, bm = ((bh * bj) * bi) * bi, nil, nil

        if (bg.BunnyHopAirAccelerate or 0) > 0 and (bg.BunnyHopAirSpeedCap or 0) > 0 then
            bm = math.min(bk, bg.BunnyHopAirSpeedCap)
            bl = (bg.BunnyHopAirAccelerate * bm) / aS
        else
            bm = math.min(bk, bg.AirSpeedCap)
            bl = (bg.AirAccelerate * bk) / aS
        end

        local bn = math.min(bl, bm)
        local bo = math.acos(math.clamp((bm - bn) / ba, -1, 1))

        if bf and aC.fastTurn then
            local bp = math.min(bl, 2 * bm)
            local bq = math.acos(math.clamp((-bp / 2) / ba, -1, 1))
            local br = math.atan2(bp * math.sin(bq), ba + bp * math.cos(bq))

            if br <= math.abs(bd) then
                bo = bq
            end
        end

        local bp = be > 0 and bc + bo or bc - bo
        local bq = Vector3.new(-math.sin(bp), 0, -math.cos(bp))
        local br = (CFrame.Angles(0, a3.LookYaw, 0)):VectorToObjectSpace(bq)

        a3.Move = Vector2.new(math.clamp(br.X, -1, 1), math.clamp(br.Z, -1, 1))
    end
    local function K(a2)
        if not aC.aa then
            return
        end
        if aC.aaOffShot then
            local a3 = p()

            if a3 and a3.IsShooting then
                return
            end
        end

        local a3 = a2.LookYaw
        local a4 = a3

        if aC.aaBase == 'At Targets' then
            local a5, a6 = (U()).Position, nil

            for a7, a8 in ipairs(aa.entities())do
                if h(a8) then
                    local a9 = F(a8, 'HumanoidRootPart')

                    if a9 then
                        local ba = a9.HumanoidRootPart.Position - a5

                        if not a6 or ba.Magnitude < a6 then
                            a6 = ba.Magnitude
                            a4 = math.atan2(-ba.X, -ba.Z)
                        end
                    end
                end
            end
        end

        local a5 = a4

        if aC.aaManual == 'Left' then
            a5 = a4 + math.pi / 2
        elseif aC.aaManual == 'Right' then
            a5 = a4 - math.pi / 2
        elseif aC.aaManual == 'Back' then
            a5 = a4 + math.pi
        elseif aC.aaYaw == 'Backwards' then
            a5 = a4 + math.pi
        elseif aC.aaYaw == 'Sideways' then
            a5 = a4 + math.pi / 2
        elseif aC.aaYaw == 'Spin' then
            aX = D(aX + math.rad(aC.aaSpin))
            a5 = aX
        elseif aC.aaYaw == 'Jitter' then
            a_ = a_ + 1

            if a_ >= math.max(aC.aaJitterDelay, 1) then
                a_ = 0
                aY = not aY
            end

            a5 = (a4 + math.pi) + (aY and 1 or -1) * math.rad(aC.aaJitter)
        end

        a5 = D(a5)

        local a6 = a2.Move

        if typeof(a6) == 'Vector2' and a6.Magnitude > 0 then
            local a7 = (CFrame.Angles(0, a3, 0)):VectorToWorldSpace(Vector3.new(a6.X, 0, a6.Y))
            local a8 = (CFrame.Angles(0, a5, 0)):VectorToObjectSpace(a7)

            a2.Move = Vector2.new(math.clamp(a8.X, -1, 1), math.clamp(a8.Z, -1, 1))
        end

        a2.LookYaw = a5

        if aC.aaPitch == 'Down' then
            a2.VerticalLook = -1
        elseif aC.aaPitch == 'Up' then
            a2.VerticalLook = 1
        elseif aC.aaPitch == 'Jitter' then
            a0 = a0 + 1

            if a0 >= math.max(aC.aaJitterDelay, 1) then
                a0 = 0
                aZ = not aZ
            end

            a2.VerticalLook = aZ and 1 or -1
        end
    end

    local a2, a3, a4, a5, a6, a7 = require(L.MovementV2.Buttons), nil, false, false, 0, RaycastParams.new()

    a7.FilterType = Enum.RaycastFilterType.Exclude
    a3 = function(a8)
        local a9, ba = a8.HumanoidRootPart, a8.GlobalVelocity

        if not a9 or typeof(ba) ~= 'Vector3' then
            return false
        end

        local bb = Vector3.new(ba.X, 0, ba.Z)

        if bb.Magnitude < 4 then
            return false
        end

        a7.FilterDescendantsInstances = {
            _.Character,
            at,
            workspace:FindFirstChild'Debris',
        }

        local bc = (a9.Position + bb * (2 / aS)) + bb.Unit * 0.6

        return workspace:Raycast(bc, Vector3.new(0, -4.5, 0), a7) == nil
    end

    local a8, a9 = 0, 0

    local function o(ba, bb)
        if not aC.landBrake or type(bb) ~= 'table' then
            return
        end

        local bc = j()
        local bd = bc.BunnyHopPenaltyThreshold or 0

        if bd <= 0 then
            return
        end

        local be, bf = bb.Velocity, bb.Position

        if typeof(be) ~= 'Vector3' or typeof(bf) ~= 'Vector3' or be.Y > 0 then
            return
        end

        local bg, bh = math.sqrt(be.X * be.X + be.Z * be.Z), bd - 0.15

        if bg <= bh then
            return
        end

        local bi = 1 / aS

        a7.FilterDescendantsInstances = {
            _.Character,
            at,
            workspace:FindFirstChild'Debris',
        }

        local bj = bf + Vector3.new(be.X, 0, be.Z) * (4 * bi)
        local bk = workspace:Raycast(bj + Vector3.new(0, 3, 0), Vector3.new(0, -90, 0), a7)

        if not bk then
            return
        end

        local bl, bm, bn = (bf.Y - bk.Position.Y) - a8, be.Y, 0

        while bn < 48 do
            bm = bm - bc.Gravity * bi
            bl = bl + bm * bi

            if bl <= 0 then
                break
            end

            bn = bn + 1
        end

        local bo = bc.MaxSpeed

        if type(bb.BaseMoveSpeed) == 'number' then
            bo = math.clamp(bb.BaseMoveSpeed, 0, bc.MaxBaseMoveSpeed or bb.BaseMoveSpeed)
        end

        local bp = 1

        if type(bb.Stamina) == 'number' then
            bp = math.clamp((bb.Stamina + (bc.StaminaRecoveryRate or 0) * bi) / math.max(bc.StaminaMax or 100, 1), 0, 1)
        end

        local bq = (((bc.AirAccelerate * bo) * bp) * bp) * bi

        if bq <= 0.01 then
            return
        end

        local br = bg - bh

        if bn > math.ceil(br / bq) + 1 then
            return
        end

        local bs, bt = math.clamp(((bh * bh - bg * bg) - bq * bq) / ((2 * bg) * bq), 
-1, 1), math.atan2(-be.X, -be.Z)
        local bu = bt + math.acos(bs)
        local bv = Vector3.new(-math.sin(bu), 0, -math.cos(bu))
        local bw = (CFrame.Angles(0, ba.LookYaw, 0)):VectorToObjectSpace(bv)

        ba.Move = Vector2.new(math.clamp(bw.X, -1, 1), math.clamp(bw.Z, -1, 1))
    end

    local ba

    ba = Q(ax.SampleInput, function(bb, ...)
        local bc = not aa.unloaded and (not m() and (aC.bhop and aR or aC.speed))

        if not aa.unloaded and (aC.longJump and (bb.OnGround and (not m() and a3(bb)))) then
            bb.JumpPulsePending = true
            a4 = true
        end

        local bd, be = ..., ba(bb, ...)

        if aa.unloaded or be == nil then
            return be
        end
        if bc then
            local bf = bb.OnGround == true and not aW

            be.Buttons = a2.with(be.Buttons, a2.Jump, bf)
            aW = bf
        else
            aW = false
        end

        local bf = bb.OnGround == true

        if a5 and (not bf and (aC.boostJump or a4)) then
            a6 = aC.duckTicks
        end
        if bf then
            a4 = false
        end

        a5 = bf

        if a6 > 0 and not bf then
            a6 = a6 - 1
            be.Buttons = a2.with(be.Buttons, a2.Duck, true)
        elseif bf then
            a6 = 0
        end

        local bg = type(bd) == 'table' and bd.State or nil

        v(bb, be, bg)

        if bc and type(bg) == 'table' then
            if bf then
                if os.clock() - a9 > 1 and typeof(bg.Position) == 'Vector3' then
                    a9 = os.clock()
                    a7.FilterDescendantsInstances = {
                        _.Character,
                        at,
                        workspace:FindFirstChild'Debris',
                    }

                    local bh = workspace:Raycast(bg.Position + Vector3.new(0, 3, 0), Vector3.new(0, 
-12, 0), a7)

                    if bh then
                        a8 = bg.Position.Y - bh.Position.Y
                    end
                end
            else
                pcall(o, be, bg)
            end
        end
        if aC.speed and (bb.OnGround and (not m() and (typeof(be.Move) == 'Vector2' and be.Move.Magnitude == 0))) then
            be.Move = Vector2.new(0, -1)
        end

        K(be)

        aH.sentYaw, aH.sentPitch = be.LookYaw, be.VerticalLook

        return be
    end)
end

function aa.hookSpeedPenalty()
    if aa.unloaded or aa.speedPenaltyHooked then
        return
    end

    aa.speedPenaltyHooked = true

    local aS

    for aU, aV in ipairs(getgc(true))do
        if type(aV) == 'table' then
            local aW, aX = pcall(rawget, aV, '_accumulatorSeconds')

            if aW and (type(aX) == 'number' and type(rawget(aV, '_options')) == 'table') then
                aS = aV

                break
            end
        end
    end

    local aU = aS and aS._options

    if aU then
        aU.__zbScoped = rawget(aU, '__zbScoped') or aU.ResolveScopedState
        aU.__zbBaseSpeed = rawget(aU, '__zbBaseSpeed') or aU.ResolveBaseMoveSpeed

        local aV, aW, aX = aU.__zbScoped, aU.__zbBaseSpeed, ay.Default and ay.Default.MaxBaseMoveSpeed or 19.5

        if aV then
            aU.ResolveScopedState = function(...)
                if not aa.unloaded and aC.noSpeedPenalty then
                    return false
                end

                return aV(...)
            end
        end
        if aW then
            aU.ResolveBaseMoveSpeed = function(...)
                local aY, aZ = aW(...)

                if not aa.unloaded and (aC.noSpeedPenalty and (type(aY) == 'number' and aY > 0)) then
                    aY = math.max(aY, aX)
                end

                return aY, aZ
            end
        end

        aa.onUnload(function()
            if aV then
                aU.ResolveScopedState = aV
            end
            if aW then
                aU.ResolveBaseMoveSpeed = aW
            end
        end)
    else
        aa.speedPenaltyHooked = false
    end
end

do
    local aS

    aS = Q(av.setWeaponRecoil, function(aU, aV)
        if aa.unloaded or not aC.noRecoil then
            return aS(aU, aV)
        end

        return aS({
            Value = Vector3.zero,
            Damper = aU.Damper,
            Speed = aU.Speed,
        }, aV)
    end)

    local aU

    aU = Q(av.weaponKick, function(aV, aW)
        if aa.unloaded or not aC.noRecoil then
            return aU(aV, aW)
        end

        return aU({
            Value = aV.Value * 0,
            Damper = aV.Damper,
            Speed = aV.Speed,
        }, {
            Value = aW.Value * 0,
            Damper = aW.Damper,
            Speed = aW.Speed,
        })
    end)
end
do
    local aS = 2147483000
    local aU, aV = {
        WindUI = aS,
        ['WindUI/Dropdowns'] = aS + 10,
        ['WindUI/Tooltips'] = aS + 20,
        ['WindUI/Notifications'] = aS + 30,
    }, {}

    local function M()
        local aW = {
            game:GetService'CoreGui',
        }

        if gethui then
            aW[2] = gethui()
        end

        for aX, aY in ipairs(aW)do
            for aZ, a_ in ipairs(aY:GetChildren())do
                local a0 = aU[a_.Name]

                if a0 and (a_:IsA'ScreenGui' and a_.DisplayOrder ~= a0) then
                    if aV[a_] == nil then
                        aV[a_] = a_.DisplayOrder
                    end

                    a_.DisplayOrder = a0
                end
            end
        end
    end

    task.spawn(function()
        while not aa.unloaded do
            if setthreadidentity then
                pcall(setthreadidentity, 8)
            end

            pcall(M)
            task.wait(1)
        end
    end)
    aa.onUnload(function()
        for aW, aX in pairs(aV)do
            pcall(function()
                aW.DisplayOrder = aX
            end)
        end
    end)
end

local aS = Instance.new'Folder'

aS.Name = 'ZamlbloxFX'
aS.Parent = at

aa.onUnload(function()
    aS:Destroy()
end)

local aU = RaycastParams.new()

aU.FilterType = Enum.RaycastFilterType.Exclude

local function cT(aV, aW)
    if not aC.wallCheck then
        return true
    end

    local aX = (U()).Position

    aU.FilterDescendantsInstances = {
        _.Character,
        at,
    }

    local aY = workspace:Raycast(aX, aV.Position - aX, aU)

    return aY == nil or aY.Instance:IsDescendantOf(aW)
end

local aV, aW = {
    'Head',
    'UpperTorso',
    'LowerTorso',
    'LeftUpperArm',
    'LeftLowerArm',
    'LeftHand',
    'RightUpperArm',
    'RightLowerArm',
    'RightHand',
    'LeftUpperLeg',
    'LeftLowerLeg',
    'LeftFoot',
    'RightUpperLeg',
    'RightLowerLeg',
    'RightFoot',
}, {
    Head = 'Head',
    UpperTorso = 'Torso',
    LowerTorso = 'Torso',
    HumanoidRootPart = 'Torso',
    Torso = 'Torso',
    LeftUpperArm = 'Arms',
    LeftLowerArm = 'Arms',
    LeftHand = 'Arms',
    RightUpperArm = 'Arms',
    RightLowerArm = 'Arms',
    RightHand = 'Arms',
    LeftUpperLeg = 'Legs',
    LeftLowerLeg = 'Legs',
    LeftFoot = 'Legs',
    RightUpperLeg = 'Legs',
    RightLowerLeg = 'Legs',
    RightFoot = 'Legs',
}

local function bT(aX, aY)
    local aZ, a_ = at:WorldToViewportPoint(aX)

    if not a_ then
        return nil
    end

    return (Vector2.new(aZ.X, aZ.Y) - aY).Magnitude
end
local function aT()
    local aX, aY = at.ViewportSize / 2, aC.aimPart
    local aZ, a_, a0, a1 = aY == 'Closest to Crosshair' or aY == 'Random', (aC.fov)

    for a2, a3 in ipairs(aa.entities())do
        if h(a3) then
            local a4 = F(a3, 'HumanoidRootPart')

            if a4 then
                for a5, a6 in ipairs(aZ and aV or {aY})do
                    local a7 = a4:FindFirstChild(a6)

                    if a7 then
                        local a8 = bT(a7.Position, aX)

                        if a8 and (a8 < a_ and cT(a7, a4)) then
                            a0, a_, a1 = a7, a8, a4
                        end
                    end
                end
            end
        end
    end

    if aY == 'Random' and a1 then
        local a2 = {}

        for a3, a4 in ipairs(aV)do
            local a5 = a1:FindFirstChild(a4)

            if a5 and cT(a5, a1) then
                a2[#a2 + 1] = a5
            end
        end

        if #a2 > 0 then
            return a2[math.random(#a2)]
        end
    end

    return a0
end
local function TT(aX, aY, aZ)
    local a_ = Instance.new'Part'

    a_.Anchored, a_.CanCollide, a_.CanQuery, a_.CanTouch, a_.CastShadow = true, false, false, false, false
    a_.Material = Enum.Material.Neon
    a_.Color = aZ
    a_.Size = aX
    a_.CFrame = aY
    a_.Parent = aS;

    (ap:Create(a_, TweenInfo.new(aC.tracerLife, Enum.EasingStyle.Quad), {Transparency = 1})):Play()
    as:AddItem(a_, aC.tracerLife + 0.1)

    return a_
end

local aX, aY = {}, 0

function drawTracer(aZ, a_, a0)
    local a1 = aZ

    if aC.tracerFrom == 'Gun' then
        local a2 = p()
        local a3 = a2 and (a2.Viewmodel and a2.Viewmodel.Model)
        local a4 = a3 and a3:FindFirstChild('Muzzle', true)

        if a4 and a4:IsA'BasePart' then
            a1 = a4.Position
        elseif a4 and a4:IsA'Attachment' then
            a1 = a4.WorldPosition
        else
            a1 = (U() * CFrame.new(0.35, -0.35, -1.2)).Position
        end
    end

    local a2 = aD

    if aC.tracerRainbow then
        aY = (aY + 0.07) % 1
        a2 = Color3.fromHSV(aY, 0.85, 1)
    end

    local a3, a4, a5 = aC.tracerLife, aC.tracerWidth, (a_ - a1).Magnitude

    if aC.tracer and a5 > 0.5 then
        if aC.tracerStyle == 'Beam' then
            local a6 = Instance.new'Part'

            a6.Anchored, a6.CanCollide, a6.CanQuery, a6.CanTouch = true, false, false, false
            a6.Transparency, a6.Size, a6.CFrame = 1, Vector3.new(0.1, 0.1, 0.1), CFrame.new(a1)
            a6.Parent = aS

            local a7, a8 = Instance.new('Attachment', a6), Instance.new('Attachment', a6)

            a8.WorldPosition = a_

            local a9 = Instance.new'Beam'

            a9.Attachment0, a9.Attachment1 = a7, a8
            a9.Width0, a9.Width1 = a4 * 2.5, a4 * 0.6
            a9.FaceCamera = true
            a9.LightEmission, a9.LightInfluence = 1, 0
            a9.Color = ColorSequence.new(a2)
            a9.Parent = a6

            task.spawn(function()
                local ba = os.clock()

                while a6.Parent and os.clock() - ba < a3 do
                    local bb = (os.clock() - ba) / a3

                    a9.Transparency = NumberSequence.new(bb * 0.9, math.min(1, 0.3 + bb))

                    task.wait(0.03)
                end

                a6:Destroy()
            end)
        elseif aC.tracerStyle == 'Lightning' then
            local a6, a7 = math.clamp(math.floor(a5 / 4), 4, 14), (a_ - a1).Unit
            local a8 = a7:Cross(Vector3.new(0, 1, 0))

            if a8.Magnitude < 0.001 then
                a8 = Vector3.new(1, 0, 0)
            end

            a8 = a8.Unit

            local a9, ba = (a8:Cross(a7)).Unit, a1

            for bb = 1, a6, 1 do
                local bc = a1 + (a_ - a1) * (bb / a6)

                if bb < a6 then
                    bc = (bc + (a8 * (math.random() - 0.5)) * 0.9) + (a9 * (math.random() - 0.5)) * 0.9
                end

                local bd = (bc - ba).Magnitude

                if bd > 0.05 then
                    TT(Vector3.new(a4, a4, bd), CFrame.lookAt((ba + bc) / 2, bc), a2)
                end

                ba = bc
            end
        elseif aC.tracerStyle == 'Laser' then
            -- 激光柱：外圈光晕 + 内层色柱 + 白色炽热芯 + 枪口能量球 + 命中爆闪和火花
            local a6 = (a_ - a1).Unit
            local a7 = (a1 + a_) * 0.5
            local a8 = math.clamp(a4 * 1.6, 0.04, 0.6)
            local a9 = math.clamp(a4 * 7, 0.35, 2.4)
            local ba = math.clamp(a5 * 0.7, 6, 22)

            local function bB(bc, bd, be, bf)
                local bg = Instance.new'Part'

                bg.Anchored, bg.CanCollide, bg.CanQuery, bg.CanTouch, bg.CastShadow = true, false, false, false, false
                bg.Material = Enum.Material.Neon
                bg.Color, bg.Transparency, bg.Size, bg.CFrame = bd, be, bf, bc
                bg.Parent = aS
                as:AddItem(bg, a3 + 0.6)

                return bg
            end

            local bb = bB(CFrame.lookAt(a7, a_), a2, 0.55, Vector3.new(a9, a9, a5))
            local bc = bB(CFrame.lookAt(a7, a_), a2, 0.15, Vector3.new(a8 * 2.4, a8 * 2.4, a5))
            local bd = bB(CFrame.lookAt(a7, a_), aE, 0.05, Vector3.new(a8, a8, a5))
            local be = bB(CFrame.new(a1), a2, 0.05, Vector3.new(a9 * 0.9, a9 * 0.9, a9 * 0.9))
            local bf = bB(CFrame.new(a_), aE, 0.02, Vector3.new(a9 * 1.2, a9 * 1.2, a9 * 1.2))

            local bg = Instance.new'PointLight'

            bg.Color, bg.Range, bg.Brightness = a2, ba, 4
            bg.Parent = be

            local bh = Instance.new'ParticleEmitter'

            bh.LightEmission, bh.LightInfluence = 1, 0
            bh.Color = ColorSequence.new(a2, aE)
            bh.Transparency = NumberSequence.new{
                NumberSequenceKeypoint.new(0, 0),
                NumberSequenceKeypoint.new(1, 1),
            }
            bh.Size = NumberSequence.new(math.max(a8, 0.12))
            bh.Lifetime = NumberRange.new(0.08, 0.3)
            bh.Speed = NumberRange.new(2, 9)
            bh.SpreadAngle = Vector2.new(180, 180)
            bh.Rotation = NumberRange.new(-180, 180)
            bh.Parent = bf
            bh:Emit(math.clamp(math.floor(12 + a5 * 0.4), 12, 40))

            task.spawn(function()
                local bi = os.clock()

                while bb.Parent and os.clock() - bi < a3 do
                    local bk = (os.clock() - bi) / a3
                    local bl = 1 + math.sin(bk * math.pi * 7) * 0.1

                    bb.Transparency = 0.55 + bk * 0.45
                    bc.Transparency = 0.15 + bk * 0.85
                    bd.Transparency = 0.05 + bk * 0.95
                    be.Transparency = 0.05 + bk * 0.95
                    be.Size = Vector3.new(a9, a9, a9) * (1 - bk * 0.5)
                    bf.Transparency = 0.02 + bk * 0.98
                    bf.Size = Vector3.new(a9 * 1.2, a9 * 1.2, a9 * 1.2) * (1 - bk * 0.55)
                    bg.Brightness = 4 * (1 - bk) * bl
                    bg.Range = ba * (1 - bk * 0.5)

                    task.wait(0.03)
                end

                for bk, bl in ipairs{bb, bc, bd, be, bf} do
                    pcall(function()
                        bl:Destroy()
                    end)
                end
            end)
        else
            TT(Vector3.new(a4, a4, a5), CFrame.lookAt((a1 + a_) / 2, a_), a2)
        end
    end
    if aC.impact and a0 then
        local a6 = aC.impactSize
        local a7 = TT(Vector3.new(a6, a6, a6), CFrame.new(a_), aE)

        if aC.impactGlow then
            local a8 = Instance.new'PointLight'

            a8.Color, a8.Range, a8.Brightness = aE, 6, 2
            a8.Parent = a7
        end
    end
end

local aZ = {
    factor = {},
    samples = {},
    meta = {},
}

do
    local a_ = 'zaml/bloxstrike/damage_calibration.json'

    pcall(function()
        if isfile and isfile(a_) then
            local a0 = ar:JSONDecode(readfile(a_))

            if type(a0) == 'table' then
                aZ.factor, aZ.samples = a0.factor or {}, a0.samples or {}
            end
        end
    end)

    local function E()
        pcall(function()
            if isfolder and (makefolder and not isfolder'zaml/bloxstrike') then
                if not isfolder'zaml' then
                    makefolder'zaml'
                end

                makefolder'zaml/bloxstrike'
            end

            writefile(a_, ar:JSONEncode{
                factor = aZ.factor,
                samples = aZ.samples,
            })
        end)
    end

    local a0, a1 = false, false

    local function z()
        a0 = true

        if a1 then
            return
        end

        a1 = true

        task.delay(10, function()
            a1 = false

            if a0 and not aa.unloaded then
                a0 = false

                E()
            end
        end)
    end

    aa.onUnload(function()
        if a0 then
            a0 = false

            E()
        end
    end)

    function aZ.key(a2, a3, a4)
        return tostring(a2) .. ('|' .. (tostring(a3) .. ('|' .. ((a4 or 0) > 0 and 'wall' or 'open'))))
    end
    function aZ.get(a2)
        return math.clamp(aZ.factor[a2] or 1, 0.6, 1.4)
    end
    function aZ.expect(a2, a3, a4)
        aZ.meta[a2] = {
            key = a3,
            raw = a4,
            at = os.clock(),
        }
    end
    function aZ.observe(a2, a3, a4)
        local a5 = aZ.meta[a2]

        aZ.meta[a2] = nil

        if not a5 or os.clock() - a5.at > 1.5 or not a5.raw or a5.raw <= 0 then
            return
        end
        if a4 and a5.raw >= a4 then
            return
        end

        local a6, a7 = math.clamp(a3 / a5.raw, 0.05, 2), (aZ.samples[a5.key] or 0) + 1
        local a8, a9 = aZ.factor[a5.key] or a6, a7 <= 3 and 1 / a7 or 0.3

        aZ.factor[a5.key] = a8 + (a6 - a8) * a9
        aZ.samples[a5.key] = a7

        z()
    end
    function aZ.reset()
        aZ.factor, aZ.samples, aZ.meta = {}, {}, {}

        z()
    end
end

local a_ = {}

do
    local a0, a5, a6 = 0.8, {
        Head = 'head',
        UpperTorso = 'body',
        LowerTorso = 'body',
        HumanoidRootPart = 'body',
        LeftUpperArm = 'arm',
        LeftLowerArm = 'arm',
        LeftHand = 'arm',
        RightUpperArm = 'arm',
        RightLowerArm = 'arm',
        RightHand = 'arm',
        LeftUpperLeg = 'leg',
        LeftLowerLeg = 'leg',
        LeftFoot = 'leg',
        RightUpperLeg = 'leg',
        RightLowerLeg = 'leg',
        RightFoot = 'leg',
    }, {}

    -- 命中日志沿用的是 Prison Life 的原始文案，部位用英文名
    local PartName = {
        head = 'Head',
        body = 'Body',
        arm = 'Arm',
        leg = 'Leg',
    }

    ------------------------------------------------------------------
    -- 命中日志：整段移植自 Prison Life（BoarsKillfeed）
    -- 左上角滚动列表，命中 / 击杀共用一种条目，富文本按部位配色，
    -- 最新一条在最下方，超过上限先移除最旧的一条，到期统一淡出。
    ------------------------------------------------------------------
    local TweenService = ap

    local feedGui = Instance.new'ScreenGui'

    feedGui.Name = 'BoarsKillfeed'
    feedGui.ResetOnSpawn = false
    feedGui.DisplayOrder = 9600
    feedGui.IgnoreGuiInset = true

    local feedHost

    pcall(function()
        feedHost = gethui and gethui() or _:WaitForChild'PlayerGui'
    end)

    feedHost = feedHost or game:GetService'CoreGui'

    local parented = pcall(function()
        feedGui.Parent = feedHost
    end)

    if not parented or not feedGui.Parent then
        pcall(function()
            feedGui.Parent = _:WaitForChild'PlayerGui'
        end)
    end

    aa.onUnload(function()
        pcall(function()
            feedGui:Destroy()
        end)
    end)

    local feedContainer = Instance.new'Frame'

    feedContainer.Name = 'FeedContainer'
    feedContainer.AnchorPoint = Vector2.new(0, 0)
    feedContainer.Position = UDim2.new(0, 12, 0, 92)
    feedContainer.Size = UDim2.fromOffset(0, 0)
    feedContainer.AutomaticSize = Enum.AutomaticSize.XY
    feedContainer.BackgroundTransparency = 1
    feedContainer.ClipsDescendants = false
    feedContainer.Parent = feedGui

    local feedScale = Instance.new'UIScale'

    feedScale.Name = 'FeedScale'
    feedScale.Scale = math.clamp(tonumber(aC.hitLogScale) or 0.78, 0.4, 2)
    feedScale.Parent = feedContainer

    local listLayout = Instance.new'UIListLayout'

    listLayout.Name = 'Layout'
    listLayout.FillDirection = Enum.FillDirection.Vertical
    listLayout.HorizontalAlignment = Enum.HorizontalAlignment.Left
    listLayout.VerticalAlignment = Enum.VerticalAlignment.Top
    listLayout.Padding = UDim.new(0, math.max(0, tonumber(aC.hitLogLineGap) or 1))
    listLayout.SortOrder = Enum.SortOrder.LayoutOrder
    listLayout.Parent = feedContainer

    local activeEntries = {}
    local entryOrder = 0

    local function feedName(player)
        if type(player) == 'table' and player.IsZombie then
            return 'Zombie'
        end

        return (player and (player.DisplayName or player.Name)) or '未知'
    end

    local function escRich(text)
        return (tostring(text):gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;'))
    end

    local function formatWeaponName(weapon)
        if not weapon or weapon == '' or weapon == 'Gun' or weapon == 'Combat' then
            return nil
        end

        return weapon
    end

    local function currentWeapon()
        local raw = _:GetAttribute'CurrentEquipped'

        if type(raw) == 'string' and raw ~= '' then
            local ok, data = pcall(function()
                return ar:JSONDecode(raw)
            end)

            if ok and type(data) == 'table' and type(data.Name) == 'string' and data.Name ~= '' then
                return data.Name
            end
        end

        local character = _.Character
        local tool = character and character:FindFirstChildOfClass'Tool'

        return (tool and tool.Name) or 'Gun'
    end

    local function scheduleExpire(entryData, duration)
        local token = (entryData.token or 0) + 1

        entryData.token = token

        local entry = entryData.frame

        task.delay(duration, function()
            if entryData.token ~= token then
                return
            end
            if not (entry and entry.Parent) then
                return
            end

            local fadeOut = TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In)

            TweenService:Create(entry, fadeOut, {
                BackgroundTransparency = 1,
            }):Play()

            local accent = entry:FindFirstChild'Accent'

            if accent then
                TweenService:Create(accent, fadeOut, {
                    BackgroundTransparency = 1,
                }):Play()
            end

            for _, child in ipairs(entry:GetChildren()) do
                if child:IsA'TextLabel' then
                    TweenService:Create(child, fadeOut, {
                        TextTransparency = 1,
                    }):Play()
                end
            end

            task.wait(0.32)

            local index = table.find(activeEntries, entryData)

            if index then
                table.remove(activeEntries, index)
            end
            if entry and entry.Parent then
                entry:Destroy()
            end
        end)
    end

    -- extra.kind = 'hit' 表示命中播报（未击杀）；否则按击杀处理
    local function push(killer, victim, weaponName, isHeadshot, extra, force)
        if not force and not aC.hitLogs then
            return
        end
        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end

        extra = extra or {}

        local isHit = extra.kind == 'hit'

        if isHit then
            if not force and aC.hitLogShowHits == false then
                return
            end
            if killer ~= _ then
                return
            end
        end
        if aC.hitLogOnlyLocal and killer ~= _ and victim ~= _ then
            return
        end

        local maxItems = math.max(1, tonumber(aC.hitLogMax) or 5)
        local duration = math.max(1, tonumber(aC.hitLogDuration) or 5)
        local partKey = extra.part or ((isHeadshot and 'head') or 'body')
        local partName = PartName[partKey] or partKey

        while #activeEntries >= maxItems do
            local oldest = table.remove(activeEntries, 1)

            if oldest and oldest.frame then
                pcall(function()
                    oldest.frame:Destroy()
                end)
            end
        end

        entryOrder = entryOrder + 1

        local entry = Instance.new'Frame'

        entry.Name = 'Entry_' .. entryOrder
        entry.LayoutOrder = entryOrder
        entry.AutomaticSize = Enum.AutomaticSize.XY
        entry.Size = UDim2.new(0, 0, 0, 18)
        entry.BackgroundTransparency = 1
        entry.BorderSizePixel = 0
        entry.Parent = feedContainer

        local line = Instance.new'TextLabel'

        line.Name = 'Line'
        line.AutomaticSize = Enum.AutomaticSize.XY
        line.BackgroundTransparency = 1
        line.BorderSizePixel = 0
        line.Font = Enum.Font.GothamMedium
        line.TextSize = tonumber(aC.hitLogTextSize) or 14
        line.RichText = true
        line.TextXAlignment = Enum.TextXAlignment.Left
        line.TextYAlignment = Enum.TextYAlignment.Center
        line.TextColor3 = Color3.fromRGB(228, 233, 240)
        line.TextStrokeColor3 = Color3.new(0, 0, 0)
        line.TextStrokeTransparency = 0.55
        line.TextTransparency = 1
        line.Parent = entry

        local entryData = {
            frame = entry,
            created = os.clock(),
            victim = victim,
            isHit = isHit,
            damage = extra.damage,
            part = partName,
            hp = extra.hp,
            died = extra.died == true,
            weapon = weaponName,
            label = line,
        }

        function entryData.render()
            local nameHtml = string.format('<font color="#46D6E8">%s</font>', escRich(feedName(entryData.victim)))
            local partHtml = string.format('<font color="#FF5A5A">%s</font>', escRich(entryData.part or 'Body'))
            local weaponHtml = string.format('<font color="#E6E9EE">%s</font>', escRich(formatWeaponName(entryData.weapon) or 'Gun'))
            local text = string.format('hit %s in the %s with %s', nameHtml, partHtml, weaponHtml)

            if entryData.damage ~= nil then
                local damageHtml = string.format('<font color="#FF5A5A">%d</font>', math.floor((tonumber(entryData.damage) or 0) + 0.5))
                local healthHtml = string.format('<font color="#7CE87C">%d</font>', math.max(0, math.floor((tonumber(entryData.hp) or 0) + 0.5)))

                text = text .. string.format(' for %s damage (%s health remaining)', damageHtml, healthHtml)
            end
            if entryData.died then
                text = text .. ' <font color="#FF6B6B">The enemy has died</font>'
            end

            entryData.label.Text = text

            -- 手机 / 小窗口：一行太长会超出屏幕，按屏幕宽度截断
            local viewport = (workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize) or Vector2.new(1920, 1080)
            local maxWidth = math.max(180, viewport.X - 40)

            if entryData.label.AbsoluteSize.X > maxWidth then
                entryData.label.AutomaticSize = Enum.AutomaticSize.Y
                entryData.label.Size = UDim2.fromOffset(maxWidth, 18)
                entryData.label.TextTruncate = Enum.TextTruncate.AtEnd
                entryData.label.TextWrapped = false
            end
        end

        entryData.render()

        table.insert(activeEntries, entryData)

        TweenService:Create(line, TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
            TextTransparency = 0,
        }):Play()

        scheduleExpire(entryData, duration)
    end

    local function applyOptions()
        feedScale.Scale = math.clamp(tonumber(aC.hitLogScale) or 0.78, 0.4, 2)
        listLayout.Padding = UDim.new(0, math.max(0, tonumber(aC.hitLogLineGap) or 1))

        for _, entryData in ipairs(activeEntries) do
            if entryData.label then
                entryData.label.TextSize = tonumber(aC.hitLogTextSize) or 14
            end
        end
    end

    local function testVictim()
        for _, player in ipairs(u:GetPlayers()) do
            if player ~= _ then
                return player
            end
        end

        return {
            Name = 'TestTarget',
            DisplayName = 'TestTarget',
        }
    end

    local function testKill()
        push(_, testVictim(), currentWeapon(), math.random(1, 2) == 1, {
            kind = 'kill',
            damage = math.random(80, 120),
            part = 'head',
            hp = 0,
            died = true,
        }, true)
    end

    local function testHit()
        local victim = testVictim()
        local weapon = currentWeapon()

        for index = 1, 3 do
            push(_, victim, weapon, false, {
                kind = 'hit',
                damage = math.random(18, 34),
                part = 'body',
                hp = math.random(20, 60),
                died = false,
            }, true)
        end
    end

    a_.feed = {
        push = push,
        applyOptions = applyOptions,
        testKill = testKill,
        testHit = testHit,
    }

    local bc = {}

    pcall(function()
        local bd = require(L.Controllers.HordeController)

        aa.connect(bd.HitConfirmed, function(be, bf)
            local bg = table.remove(bc, 1)

            if not bg then
                return
            end

            local bh = be and 'head' or a5[bg.part] or 'body'

            if bh == 'head' and not be then
                bh = 'body'
            end

            local character = bg.plr and bg.plr.Character
            local hpNow = character and tonumber(character:GetAttribute'Health')
            local damage = (hpNow ~= nil and bg.hp ~= nil) and math.max(0, bg.hp - hpNow) or nil

            if damage and damage <= 0 then
                damage = nil
            end
            if a_.onConfirm then
                pcall(a_.onConfirm, bf and 'kill' or 'hit', bg.plr, 0, bg.plr.Character, bg.pos)
                pcall(function()
                    if _G.ZB and _G.ZB.hitEffect and _G.HitEffect and bg.pos then
                        _G.HitEffect.Create(bg.pos, nil, nil, bf == true)
                    end
                end)
            end

            push(_, bg.plr, currentWeapon(), bh == 'head', {
                kind = bf and 'kill' or 'hit',
                damage = damage,
                part = bh,
                hp = hpNow,
                died = bf == true,
            })
        end)
    end)

    function a_.shot(bd, be, bf)
        if not bd then
            return
        end
        if type(bd) == 'table' and bd.IsZombie then
            local character = bd.Character

            bc[#bc + 1] = {
                at = os.clock(),
                part = be or '?',
                pos = bf,
                plr = bd,
                hp = character and tonumber(character:GetAttribute'Health') or nil,
            }

            return
        end
        if a6[bd] then
            return
        end

        local bg = bd.Character

        a6[bd] = {
            at = os.clock(),
            part = be or '?',
            hp = bg and tonumber(bg:GetAttribute'Health') or 100,
            pos = bf,
        }
    end

    aa.connect(O.Heartbeat, function()
        local bd = os.clock()

        while bc[1] and bd - bc[1].at > a0 do
            table.remove(bc, 1)
        end

        if next(a6) == nil then
            return
        end
        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end

        for be, bf in pairs(a6)do
            local bg = be.Parent and be.Character
            local bh, bi = bg and tonumber(bg:GetAttribute'Health'), a5[bf.part] or 'body'

            if not bg then
                a6[be] = nil
            elseif bg:GetAttribute'Dead' == true or bh and bh <= 0 then
                aK[be] = nil

                if a_.onConfirm then
                    pcall(a_.onConfirm, 'kill', be, bf.hp, bg, bf.pos)
                    pcall(function()
                        if _G.ZB and _G.ZB.hitEffect and _G.HitEffect and bf.pos then
                            _G.HitEffect.Create(bf.pos, nil, nil, true)
                        end
                    end)
                end

                push(_, be, currentWeapon(), bi == 'head', {
                    kind = 'kill',
                    damage = math.max(0, bf.hp - math.max(bh or 0, 0)),
                    part = bi,
                    hp = 0,
                    died = true,
                })

                a6[be] = nil
            elseif bh and bh < bf.hp then
                aZ.observe(be, bf.hp - bh, bf.hp)

                aK[be] = nil

                if a_.onConfirm then
                    pcall(a_.onConfirm, 'hit', be, bf.hp - bh, bg, bf.pos)
                    pcall(function()
                        if _G.ZB and _G.ZB.hitEffect and _G.HitEffect and bf.pos then
                            _G.HitEffect.Create(bf.pos, nil, nil, false)
                        end
                    end)
                end

                push(_, be, currentWeapon(), bi == 'head', {
                    kind = 'hit',
                    damage = bf.hp - bh,
                    part = bi,
                    hp = bh,
                    died = false,
                })

                a6[be] = nil
            elseif bd - bf.at > a0 then
                aK[be] = (aK[be] or 0) + 1

                a6[be] = nil
            end
        end
    end)
end

local a0, a1 = require(L.Components.Common.GetRayIgnore), {at = 0}

local function GT()
    local a2, a3 = os.clock(), _.Character

    if a1.list and (a1.char == a3 and a2 - a1.at < 0.1) then
        return a1.list
    end

    a1.at, a1.char = a2, a3

    local a4, a5 = pcall(a0)
    local a6 = {}

    a1.list = a6

    if a4 and type(a5) == 'table' then
        for a7, a8 in ipairs(a5)do
            a6[#a6 + 1] = a8
        end
    end

    a6[#a6 + 1] = _.Character
    a6[#a6 + 1] = at

    return a6
end
local function JT(a2, a3, a4, a5)
    local a6 = a4[#a4]
    local a7, a8 = a6 and a6.Position or a2 + a3 * a5, false

    for a9, ba in ipairs(a4)do
        local bb = ba.Instance and MT(ba.Instance)

        if bb and (bb ~= _ and not k(bb)) then
            a8 = true

            break
        end
    end

    if (aC.tracer or aC.impact) and (a8 or not aC.tracerOnlyHits) then
        pcall(drawTracer, a2, a7, a6 ~= nil)
    end

    for a9, ba in ipairs(a4)do
        local bb = ba.Instance and MT(ba.Instance)

        if bb and (bb ~= _ and not k(bb)) then
            aX[bb] = os.clock()

            a_.shot(bb, ba.Instance.Name, ba.Position)

            if aC.hitSound then
                zT(aC.hitSoundId, aC.hitVol)
            end

            break
        end
    end
end

aa.connect(O.Heartbeat, function()
    for a2, a3 in pairs(aX)do
        local a4 = a2.Parent and a2.Character

        if os.clock() - a3 > 1.5 then
            aX[a2] = nil
        elseif not a4 or a4:GetAttribute'Dead' then
            aX[a2] = nil

            if aC.killSound then
                zT(aC.killSoundId, aC.killVol)
            end
        end
    end
end)

local a2 = require(L.Database.Security.Remotes)

local function ST(a3, a4)
    return {
        Instance = a3.Instance,
        Position = a3.Position,
        Normal = a3.Normal,
        Material = a3.Material.Name,
        Exit = a4 == true,
    }
end
local function YT(a3, a4)
    return {
        Instance = a3,
        Position = a3.Position,
        Normal = -a4,
        Material = a3.Material.Name,
        Exit = false,
    }
end

local a3, a4 = {
    [Enum.Material.Plastic] = 10,
    [Enum.Material.SmoothPlastic] = 10,
    [Enum.Material.Wood] = 10,
    [Enum.Material.WoodPlanks] = 10,
    [Enum.Material.Cardboard] = 10,
    [Enum.Material.Glass] = 25,
    [Enum.Material.Fabric] = 25,
}, {
    ['Sandy Brick'] = 0,
    IndoorWall = 0,
}

local function BT(a5)
    if a5 ~= 0 then
        return a5
    end
    if workspace:GetAttribute'Map' == 'Reactor' then
        return -1
    end

    return a5
end
local function sT(a5)
    local a6 = a5.Parent

    if a6 and a6:HasTag'BreakableDoor' then
        return Enum.Material.Metal
    end

    return a5.Material
end
local function gT(a5)
    return a5:FindFirstAncestorWhichIsA'Accessory' ~= nil or a5:HasTag'CharacterAccessory' or a5.Name == 'CollisionCapsule' or a5.Name == 'HumanoidRootPart'
end

local a5 = RaycastParams.new()

a5.FilterType = Enum.RaycastFilterType.Exclude
a5.CollisionGroup = 'Bullet'

local a6 = RaycastParams.new()

a6.FilterType = Enum.RaycastFilterType.Include
a6.CollisionGroup = 'Bullet'

local a7 = {
    server = false,
    notified = false,
}

pcall(function()
    a7.router = require(L.Database.Security.Router)
end)

function a7.viewTick()
    if not a7.router then
        return nil
    end

    local a8, a9 = pcall(a7.router.broadcastRouter, 'GetRemoteViewTick')

    return a8 and (type(a9) == 'number' and a9) or nil
end
function a7.setServerHits(a8)
    a7.server = a8
end

pcall(function()
    local a8 = require(L.Shared.Raycast)

    if type(a8) == 'table' and type(rawget(a8, 'castThroughDistance')) == 'function' then
        a7.setServerHits(true)
    end
end)
task.spawn(function()
    for a8 = 1, 40, 1 do
        if aa.unloaded or a7.server then
            return
        end
        if a7.viewTick() then
            a7.setServerHits(true)

            return
        end

        task.wait(3)
    end
end)

local function uT(a8)
    if a7.server then
        return a8 and a8.Penetration or 0
    end
    if aC.wallLimit then
        return math.huge
    end
    if aC.penMod then
        return aC.penValue
    end

    return a8 and a8.Penetration or 0
end
local function UT(a8, a9, ba, bb, bc, bd)
    a5.FilterDescendantsInstances = GT()

    if bd then
        local be = workspace:FindFirstChild'Characters'

        if be then
            a5:AddToFilter(be)
        end
    end

    local be, bf, bg, bh, bi = {}, {}, {}, a8, 0

    for bj = 1, 64, 1 do
        local bk = ba - (bh - a8).Magnitude

        if bk <= 0 then
            break
        end

        local bl = workspace:Raycast(bh, a9 * bk, a5)

        if not bl then
            break
        end

        a5:AddToFilter(bl.Instance)

        if not gT(bl.Instance) then
            be[#be + 1] = ST(bl)

            if bc and bl.Instance:IsDescendantOf(bc) then
                return be, true, bi
            end
            if bb == math.huge then
                bi = bi + 1
                bh = bl.Position + a9 * 0.01
            else
                a6.FilterDescendantsInstances = {
                    bl.Instance,
                }

                local bm = bl.Position + a9 * 1000
                local bn = workspace:Raycast(bm, bl.Position - bm, a6)

                if not bn then
                    return be, false, bi, true
                end

                local bo, bp, bq = (bl.Position - bn.Position).Magnitude, bl.Instance.MaterialVariant, nil

                if bp ~= '' and a4[bp] ~= nil then
                    bg[bp] = (bg[bp] or 0) + bo
                    bq = BT(a4[bp]) + bb

                    if bg[bp] > bq then
                        return be, false, bi, true
                    end
                else
                    local br = sT(bl.Instance)

                    bf[br] = (bf[br] or 0) + bo
                    bq = BT(a3[br] or 0) + bb

                    if bf[br] > bq then
                        return be, false, bi, true
                    end
                end

                be[#be + 1] = ST(bn, true)
                bi = bi + 1
                bh = bn.Position + a9 * 0.001
            end
        end
    end

    return be, false, bi
end
local function DT(a8, a9, ba, bb, bc, bd)
    local be = bc and bc.Parent
    local bf, bg = UT(a8, a9, ba, bb, be)

    if bd and (not a7.server and (bc and not bg)) then
        bf[#bf + 1] = YT(bc, a9)
    end

    return bf
end
local function mT(a8, a9, ba, bb)
    local bc = a9 - a8
    local bd = bc.Magnitude

    if bd < 0.05 or bd > ba then
        return false, 0
    end

    local be, bf, bg, bh = UT(a8, bc.Unit, bd, bb, nil, true)

    if bh then
        return false, bg
    end

    return true, bg, be
end
local function jT(a8, a9, ba, bb, bc, bd)
    local be, bf, bg = mT(a8, a9, bb, bc)

    if not be then
        if not bd or a7.server then
            return nil
        end

        bg = {}
    end

    local bh = (a9 - a8).Unit

    bg[#bg + 1] = {
        Instance = ba,
        Position = a9,
        Normal = -bh,
        Material = ba.Material.Name,
        Exit = false,
    }

    return bg
end
local function kT(a8, a9)
    local ba = a8

    for bb, bc in ipairs(a9)do
        bc.Distance = (bc.Position - ba).Magnitude
        ba = bc.Position
    end

    return a9
end

local a8 = 0

local function FT(a9)
    local ba = a9 and a9.Properties

    if not (aC.revolverAlt and (ba and ba.ShootingOptions == 'Revolver')) then
        return nil
    end

    local bb = ba.FireModes

    return type(bb) == 'table' and (type(bb.Secondary) == 'table' and bb.Secondary) or nil
end
local function tT(a9)
    local ba = FT(a9)

    if ba and type(ba.FireRate) == 'number' then
        return ba.FireRate
    end

    return a9.Properties and a9.Properties.FireRate or 0.1
end
local function OT(a9)
    local ba = os.clock()

    if ba - a8 < 0.016666666666667 then
        return
    end

    a8 = ba

    local bb, bc = a9.Viewmodel and a9.Viewmodel.Animation, FT(a9)

    task.spawn(function()
        if setthreadidentity then
            pcall(setthreadidentity, 2)
        end
        if bb then
            local bd = false

            if bc and type(bc.Animation) == 'string' then
                bd = pcall(function()
                    bb:play(bc.Animation)
                end)
            end
            if not bd then
                pcall(function()
                    bb:play(bb:pickVariant'Shoot' or 'Shoot')
                end)
            end
        end
        if bc and type(bc.CharacterAnimation) == 'string' then
            pcall(function()
                (require(L.Components.Common.ReplicateCharacterAction))(bc.CharacterAnimation)
            end)
        end
    end)
end
local function LT()
    local a9 = U()

    if not aC.originOn then
        return a9.Position
    end

    local ba, bb = a9:ToEulerAnglesYXZ()

    return a9.Position + (CFrame.Angles(0, bb, 0)):VectorToWorldSpace(Vector3.new(aC.originX, aC.originY, aC.originZ))
end

local a9 = {
    params = RaycastParams.new(),
    last = setmetatable({}, {
        __mode = 'k',
    }),
}

a9.params.FilterType = Enum.RaycastFilterType.Exclude
a9.params.CollisionGroup = 'Bullet'

local function EU(ba)
    if not aC.bulletTp or not ba or not ba.Parent then
        return nil
    end

    local bb = ba.Position
    local bc = (U()).Position - bb
    local bd = Vector3.new(bc.X, 0, bc.Z)

    bd = bd.Magnitude > 0.01 and bd.Unit or Vector3.new(0, 0, 1)

    local be, bf, bg = bd:Cross(Vector3.new(0, 1, 0)), Vector3.new(0, 1, 0), aC.bulletTpDist
    local bh = {
        bd,
        (bd + bf).Unit,
        bf,
        be,
        -be,
        (bd + be).Unit,
        (bd - be).Unit,
        -bd,
    }

    if a9.stamp ~= a1.at or not a1.list then
        a9.params.FilterDescendantsInstances = GT()
        a9.stamp = a1.at
    end

    local bi, bj = ba.Parent, a9.last[ba] or 1

    for bk = 0, #bh - 1, 1 do
        local bl = ((bj - 1) + bk) % #bh + 1
        local bm = bh[bl]
        local bn = bb + bm * bg
        local bo = workspace:Raycast(bn, bm * -(bg + 2), a9.params)

        if bo and bo.Instance:IsDescendantOf(bi) then
            a9.last[ba] = bl

            return bn
        end
    end

    return nil
end

do
    local ba = Instance.new'Part'

    ba.Shape = Enum.PartType.Ball
    ba.Size = Vector3.new(0.35, 0.35, 0.35)
    ba.Anchored, ba.CanCollide, ba.CanQuery, ba.CanTouch, ba.CastShadow = true, false, false, false, false
    ba.Material = Enum.Material.Neon
    ba.Color = Color3.fromRGB(190, 120, 255)
    ba.Transparency = 1
    ba.Parent = aS

    aa.connect(O.RenderStepped, function()
        local bb = aC.originOn and (aC.originMarker and (aC.rage or aC.killAll or aC.loopKill))

        ba.Transparency = bb and 0.3 or 1

        if bb then
            ba.CFrame = CFrame.new(LT())
        end
    end)
end

local ba, bb, bc = setmetatable({}, {
    __mode = 'k',
}), setmetatable({}, {
    __mode = 'k',
}), 0.6

do
    local bd = setmetatable({}, {
        __mode = 'k',
    })

    aa.connect(O.Heartbeat, function(be)
        if be <= 0 then
            return
        end

        for bf, bg in ipairs(aa.entities())do
            local bh = bg ~= _ and bg.Character
            local bi = bh and bh:FindFirstChild'HumanoidRootPart'

            if bi then
                local bj, bk = bi.Position, bd[bg]

                if bk then
                    local bl = (bj - bk) / be

                    if bl.Magnitude > 80 then
                        bl = Vector3.zero
                    end

                    ba[bg] = (ba[bg] or bl):Lerp(bl, 0.35)
                end

                bd[bg] = bj

                if aC.backtrack then
                    local bl = bb[bg]

                    if not bl then
                        bl = {}
                        bb[bg] = bl
                    end

                    local bm = {
                        t = os.clock(),
                        pos = {},
                    }

                    for bn, bo in ipairs(aV)do
                        local bp = bh:FindFirstChild(bo)

                        if bp then
                            bm.pos[bo] = bp.Position
                        end
                    end

                    bm.pos.HumanoidRootPart = bj
                    bl[#bl + 1] = bm

                    while bl[1] and bm.t - bl[1].t > bc do
                        table.remove(bl, 1)
                    end
                elseif bb[bg] then
                    bb[bg] = nil
                end
            else
                bd[bg], ba[bg] = nil, nil
            end
        end
    end)
end

local function zU(bd)
    local be = aC.predictMs or 0

    if be <= 0 or not bd.Parent then
        return bd.Position
    end

    local bf = aa.ownerOf(bd.Parent)
    local bg = bf and ba[bf]

    if not bg then
        return bd.Position
    end

    return bd.Position + Vector3.new(bg.X, bg.Y * 0.5, bg.Z) * (be / 1000)
end
local function xU(bd, be, bf, bg)
    local bh = bd.Properties

    if not (bh and (bd.Identifier and be)) then
        return false
    end

    local bi = a7.server

    if bi then
        bg = nil
    end

    local bj, bk, bl, bm = {}, not bg and EU(be) or LT(), bh.Range or 500, uT(bh)
    local bn, bo = ((bg or zU(be)) - bk).Unit, {}

    for bp = 1, math.max(bh.BulletsPerShot or 1, 1), 1 do
        local bq

        if bg then
            bq = jT(bk, bg, be, bl, bm, bf)

            if not bq then
                return false
            end
        else
            bq = DT(bk, bn, bl, bm, be, bf)
        end
        if bi then
            local br = bq[#bq]

            if not (br and (br.Instance and br.Instance:IsDescendantOf(be.Parent))) then
                return false
            end

            bo[#bo + 1] = {
                Direction = bn,
                Origin = bk,
            }
        else
            bo[#bo + 1] = {
                Direction = bn,
                Origin = bk,
                Hits = kT(bk, bq),
            }
        end

        bj[#bj + 1] = bq
    end

    bd.ShotSeq = (bd.ShotSeq or 0) + 1

    local bp = {
        IsSniperScoped = bd.IsSniperScoped,
        ShootingHand = bd.ShootingHand,
        Identifier = bd.Identifier,
        Seq = bd.ShotSeq,
        Bullets = bo,
        ViewTick = bi and a7.viewTick() or nil,
        __zamlblox = bj,
    }
    local bq = pcall(a2.Inventory.ShootWeapon.Send, bp)

    if bq then
        bd.Rounds = math.max((bd.Rounds or 1) - 1, 0)
        bd.RechargeStartTime = workspace:GetServerTimeNow()

        OT(bd)
    end

    return bq
end

local bd = require(L.Database.Components.GameState)

local function lU()
    if not aC.killAllWaitRound then
        return true
    end

    local be, bf = pcall(bd.GetStateAtTime, workspace:GetServerTimeNow() + (aC.killAllLeadMs or 0) / 1000)

    return be and bf == 'Round In Progress'
end
local function rU(be, bf, bg)
    local bh = be.Properties
    local bi, bj = bh and bh.Range or 3, (U()).Position
    local bk = bg.Position - bj
    local bl = bk.Magnitude > 0 and bk.Unit or (U()).LookVector
    local bm = pcall(a2.Melee.MeleeAttack.Send, {
        Direction = bl * bi,
        Material = bg.Material.Name,
        Distance = math.min(bk.Magnitude, bi),
        Instance = bg,
        Position = bg.Position,
        Normal = -bl,
        MeleeAttack = 'BackStab',
        Identifier = be.Identifier,
    })

    if bm then
        a_.shot(bf, bg.Name)
    end

    return bm
end

do
    local be = setmetatable({}, {
        __mode = 'k',
    })

    aa.connect(O.Heartbeat, function()
        if not aC.knifeKillAll or m() or not lU() then
            return
        end

        local bf = p()
        local bg = bf and bf.Properties

        if not (bg and (bf.Identifier and (not bf.Bullet and bg.Class == 'Melee'))) then
            return
        end

        local bh, bi = (U()).Position, os.clock()

        for bj, bk in ipairs(aa.entities())do
            if ET(bk) then
                local bl = F(bk, 'UpperTorso')

                if bl and (not t(bl) and bi - (be[bk] or 0) >= aC.killAllDelay) then
                    local bm = bl.UpperTorso

                    if (bm.Position - bh).Magnitude <= aC.knifeReach then
                        if rU(bf, bk, bm) then
                            be[bk] = bi
                        end
                    end
                end
            end
        end
    end)
end

local function yU(be)
    local bf = be.Properties

    if not (bf and (bf.Rounds and be.Identifier)) then
        return false
    end

    local bg, bh, bi = workspace:GetAttribute'Gamemode' == 'Deathmatch', be.Capacity or 0, bf.Rounds - (be.Rounds or 0)
    local bj = bg and bi or math.min(bi, bh)

    if bj <= 0 then
        return false
    end

    local bk = pcall(a2.Inventory.ReloadWeapon.Send, {
        Identifier = be.Identifier,
        Capacity = bh,
        Rounds = be.Rounds,
    })

    if bk then
        be.Rounds = (be.Rounds or 0) + bj

        if not bg then
            be.Capacity = bh - bj
        end
    end

    return bk
end

local be = setmetatable({}, {
    __mode = 'k',
})

local function qU(bf)
    local bg = bf and bf.WeaponEquippedTick

    if type(bg) ~= 'number' then
        return true
    end

    local bh = be[bf]

    if not bh then
        bh = 0.5

        pcall(function()
            local bi = bf.Viewmodel.Animation:getAnimation'Equip'

            if bi and (type(bi.Length) == 'number' and bi.Length > 0) then
                bh = bi.Length
                be[bf] = bh
            end
        end)
    end

    return tick() - bg > bh * 0.925 + 0.03
end
local function vU(bf, bg)
    if bf then
        if mouse1release then
            mouse1release()
        end
        if mouse1press then
            mouse1press()
        end
    elseif FT(bg) and mouse2click then
        mouse2click()
    elseif mouse1click then
        mouse1click()
    end
end

local bf, bg, bh

do
    local bi = {
        Head = {
            'Head',
        },
        Body = {
            'UpperTorso',
            'LowerTorso',
            'HumanoidRootPart',
        },
        Multipoint = {
            'Head',
            'UpperTorso',
            'LowerTorso',
            'HumanoidRootPart',
        },
        ['Full Body'] = aV,
    }

    local function E(bj, bk, bl, bm, bn)
        local bo = (bk.Position - bj).Unit
        local bp, bq, br = UT(bj, bo, bn, bm, bl)

        if bq then
            if br > 0 and (not aC.rageAutowall and (a7.server or not aC.wallbang and not aC.wallLimit)) then
                return false, 0
            end

            return true, br
        end
        if aC.wallbang and not a7.server then
            local bs, bt, bu = UT(bj, bo, bn, math.huge, bl)

            return true, bu
        end

        return false, 0
    end

    local bj = 0.075

    local function z(bk)
        local bl = bk:GetAttribute'Armor'

        if type(bl) ~= 'string' then
            return 0, false
        end

        local bm, bn = pcall(ar.JSONDecode, ar, bl)

        if not bm or type(bn) ~= 'table' then
            return 0, false
        end

        return tonumber(bn.Health) or 0, type(bn.Type) == 'string' and bn.Type:find'Helmet' ~= nil
    end
    local function x(bk, bl, bm, bn, bo)
        local bp, bq = aW[bl], bk.DamagePerPart

        if not bp or type(bq) ~= 'table' or not bq[bp] then
            return 0
        end

        local br = bq[bp]

        br = br * (bk.RangeModifier or 1) ^ ((bm / bj) / 500)

        if bn > 0 then
            br = br * (bk.WallbangMultiplier or 0.5) ^ bn
        end

        local bs, bt = z(bo)

        if bs > 0 and (bp ~= 'Legs' and (bp ~= 'Head' or bt)) then
            br = br * (bk.ArmorPenetration or 1)
        end

        return br * (bk.BulletsPerShot or 1)
    end
    local function R(bk, bl, bm, bn)
        local bo = aZ.key(bk, aW[bl], bm)

        if a7.server then
            return bn, bo
        end

        return bn * aZ.get(bo), bo
    end
    local function l()
        return aC.minDmgOverride and aC.minDmgOverrideValue or aC.minDmg
    end

    local bk, bl, bm = nil, 0.004, 1

    local function q(bn)
        local bo, bp, bq = os.clock(), LT(), bn.Properties
        local br, bs, bt = uT(bq), bq.Range or 500, bi[aC.rageHitbox] or bi.Head

        if aC.forceBody then
            bt = bi.Body
        end

        local bu, bv, bw = l(), {}, at.ViewportSize / 2

        for bx, by in ipairs(aa.entities())do
            if ET(by) then
                local bz = F(by, 'HumanoidRootPart')

                if bz and not t(bz) then
                    local bA = (bz.HumanoidRootPart.Position - bp).Magnitude

                    if bA < aC.rageMaxDist then
                        local bB = {
                            player = by,
                            char = bz,
                            dist = bA,
                            hp = tonumber(bz:GetAttribute'Health') or 100,
                        }

                        if aC.rageTargetMode == 'Crosshair' then
                            bB.score = bT(bz.HumanoidRootPart.Position, bw) or math.huge
                        elseif aC.rageTargetMode == 'Lowest HP' then
                            bB.score = bB.hp + bA / 10000
                        else
                            bB.score = bA
                        end
                        if aC.rageSticky and by == bk then
                            bB.score = -math.huge
                        end

                        bv[#bv + 1] = bB
                    end
                end
            end
        end

        table.sort(bv, function(bx, by)
            return bx.score < by.score
        end)

        aC.rageCands = #bv

        local bx, by = {}, #bv
        local bz = bm <= by and bm or 1

        bm = 1

        for bA = 0, by - 1, 1 do
            local bB = ((bz - 1) + bA) % by + 1
            local bC = bv[bB]

            if bA > 0 and os.clock() - bo > bl then
                bm = bB

                break
            end

            local bD, bE = bC.hp, bt

            if aC.missAdapt and (aK[bC.player] or 0) >= aC.missesToBody then
                bE = bi.Body
            end

            local bF, bG = {dmg = 0}, {dmg = 0}

            for bH, bI in ipairs(bE)do
                local bJ = bC.char:FindFirstChild(bI)

                if bJ then
                    local bK = EU(bJ)
                    local bL, bM = bK ~= nil, 0

                    if not bK then
                        bK = bp
                        bL, bM = E(bp, bJ, bC.char, br, bs)

                        if bL and (aC.wallLimit and bM > aC.maxWalls) then
                            bL = false
                        end
                    end
                    if bL then
                        local bN, bO = bK ~= bp and '传送' or nil, x(bq, bI, (bJ.Position - bK).Magnitude, (aC.wallLimit and not a7.server) and 0 or bM, bC.player)
                        local bP, bQ = R(bn.Name, bI, bM, bO)

                        if bP > bF.dmg then
                            bF = {
                                part = bJ,
                                dmg = bP,
                                raw = bO,
                                key = bQ,
                                walls = bM,
                                track = bN,
                            }
                        end
                        if aW[bI] == 'Torso' and bP > bG.dmg then
                            bG = {
                                part = bJ,
                                dmg = bP,
                                raw = bO,
                                key = bQ,
                                walls = bM,
                                track = bN,
                            }
                        end
                        if bG.dmg >= bD or bF.dmg >= bD and not aC.preferBodyLethal then
                            break
                        end
                    end
                end
            end

            if aC.preferBodyLethal and (bG.part and bG.dmg >= bD) then
                bF = bG
            end

            local bH = bD <= bu and 0 or bu

            if not a7.server and (not (bF.part and (bF.dmg >= bH or bF.dmg >= bD)) and (aC.backtrack or aC.forwardTrack)) then
                local function d(bI, bJ, bK, bL)
                    local bM, bN = mT(bp, bK, bs, br)

                    if not bM or bN > 0 and (not aC.rageAutowall and (not aC.wallbang and not aC.wallLimit)) then
                        return
                    end
                    if aC.wallLimit and bN > aC.maxWalls then
                        return
                    end

                    local bO = x(bq, bI, (bK - bp).Magnitude, aC.wallLimit and 0 or bN, bC.player)
                    local bP, bQ = R(bn.Name, bI, bN, bO)

                    if bP > bF.dmg then
                        bF = {
                            part = bJ,
                            dmg = bP,
                            raw = bO,
                            key = bQ,
                            walls = bN,
                            pos = bK,
                            track = bL,
                        }
                    end
                end

                if aC.backtrack then
                    local bI, bJ = bb[bC.player], os.clock()

                    if bI then
                        for bK = #bI - 1, 1, -2 do
                            local bL = bI[bK]
                            local bM = bJ - bL.t

                            if bM > aC.backtrackMs / 1000 then
                                break
                            end
                            if os.clock() - bo > bl then
                                break
                            end

                            for bN, bO in ipairs(bE)do
                                local bP, bQ = bC.char:FindFirstChild(bO), bL.pos[bO]

                                if bP and bQ then
                                    d(bO, bP, bQ, ('回溯 %dms'):format(bM * 1000))
                                end
                            end

                            if bF.pos and (bF.dmg >= bH or bF.dmg >= bD) then
                                break
                            end
                        end
                    end
                end
                if aC.forwardTrack and not (bF.pos and (bF.dmg >= bH or bF.dmg >= bD)) then
                    local bI = ba[bC.player]

                    if bI and bI.Magnitude > 1 then
                        for bJ, bK in ipairs{0.5, 1}do
                            if os.clock() - bo > bl then
                                break
                            end

                            local bL = (aC.forwardMs * bK) / 1000

                            for bM, bN in ipairs(bE)do
                                local bO = bC.char:FindFirstChild(bN)

                                if bO then
                                    d(bN, bO, bO.Position + bI * bL, ('前追 %dms'):format(bL * 1000))
                                end
                            end

                            if bF.pos and (bF.dmg >= bH or bF.dmg >= bD) then
                                break
                            end
                        end
                    end
                end
            end
            if bF.part and (bF.dmg >= bH or bF.dmg >= bD) then
                bF.player, bF.char, bF.hp = bC.player, bC.char, bD
                bx[#bx + 1] = bF

                if not aC.rageMulti then
                    break
                end
            end
        end

        bk = bx[1] and bx[1].player or nil

        return bx
    end

    local bn, bo = {}, 0

    local function N(bp)
        local bq = os.clock()

        if bq - bo >= 1 / math.max(aC.rageScanHz, 1) then
            bo = bq
            bn = q(bp)
        else
            for br = #bn, 1, -1 do
                local bs = bn[br]

                if not bs.part.Parent or bs.char:GetAttribute'Dead' or t(bs.char) then
                    table.remove(bn, br)
                end
            end
        end

        return bn
    end

    local bp = Instance.new'Highlight'

    bp.FillTransparency = 1
    bp.OutlineColor = Color3.fromRGB(190, 120, 255)
    bp.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    bp.Enabled = false
    bp.Parent = aL

    local bq = Instance.new'BillboardGui'

    bq.Size = UDim2.fromOffset(240, 18)
    bq.StudsOffset = Vector3.new(0, 4.2, 0)
    bq.AlwaysOnTop = true
    bq.Enabled = false
    bq.Parent = aL

    local br = Instance.new'TextLabel'

    br.Size = UDim2.fromScale(1, 1)
    br.BackgroundTransparency = 1
    br.Font = Enum.Font.GothamBold
    br.TextSize = 12
    br.TextColor3 = Color3.fromRGB(205, 160, 255)
    br.TextStrokeTransparency = 0.4
    br.Parent = bq

    aa.onUnload(function()
        bp:Destroy()
        bq:Destroy()
    end)

    local function b(bs)
        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end

        local bt = aC.rageIndicator and bs ~= nil

        bp.Enabled = bt
        bq.Enabled = bt

        if not bt then
            return
        end

        bp.Adornee = bs.char
        bq.Adornee = bs.part

        local bu, bv = aK[bs.player] or 0, bs.dmg > 0 and math.ceil(bs.hp / bs.dmg) or 0

        br.Text = ('%s | %d 血 | ~%d 伤害 | %d 发%s%s'):format(bs.player.Name, math.floor(bs.hp + 0.5), math.floor(bs.dmg + 0.5), bv, bs.walls > 0 and (' | ' .. bs.walls .. ' 层墙') or '', bu > 0 and (' | ' .. bu .. ' 空枪') or '') .. (bs.track and ' | ' .. bs.track or '')
    end

    local bs, bt = 0, setmetatable({}, {
        __mode = 'k',
    })

    local function w(bu)
        if aC.rapidFire and aC.rapidUnlimited then
            return 0
        end

        local bv = tT(bu)

        if aC.rapidFire then
            bv = bv / math.max(aC.rapidMult, 1)
        end

        return bv
    end
    local function e()
        if aC.loopKill and aC.loopTarget then
            local bu = aa.byName(aC.loopTarget)
            local bv = bu and F(bu, 'Head')

            if bv and not t(bv) then
                return bv.Head
            end

            return nil
        end

        return nil
    end

    aa.connect(O.Heartbeat, function()
        bf, bg, bh = nil, nil, nil

        if m() then
            return
        end

        local bu = aC.loopKill and aC.loopTarget ~= nil or aC.killAll

        if not aC.rage and not bu then
            aC.rageStatus = nil

            return
        end

        local bv = p()

        if not bv or not bv.Bullet or not bv.Properties then
            aC.rageStatus = '无枪械'

            return
        end
        if aC.killAll and (not bv.IsReloading and (lU() and qU(bv))) then
            local bw = os.clock()

            for bx, by in ipairs(aa.entities())do
                if ET(by) then
                    local bz = F(by, 'Head')

                    if bz and (not t(bz) and bw - (bt[by] or 0) >= aC.killAllDelay) then
                        if (bv.Rounds or 0) <= 0 then
                            yU(bv)
                        end
                        if (bv.Rounds or 0) <= 0 then
                            break
                        end
                        if xU(bv, bz.Head, true) then
                            bt[by] = bw
                        end
                    end
                end
            end
        end

        local bw = e()
        local bx = (not bw and aC.rage) and N(bv) or {}

        b(not bw and bx[1] or nil)

        bg = bw or bx[1] and bx[1].part or nil
        bh = not bw and (bx[1] and bx[1].pos) or nil
        bf = bh or bg and bg.Position

        if not bg then
            aC.rageStatus = (aC.rageCands or 0) > 0 and '无视线' or '无目标'

            return
        end
        if not (bw or aC.rageAutoFire) then
            aC.rageStatus = '自动开火关闭'

            return
        end
        if (bv.Rounds or 0) <= 0 or bv.IsReloading then
            aC.rageStatus = bv.IsReloading and '换弹中' or '无弹药'

            return
        end
        if not qU(bv) then
            aC.rageStatus = '装备中'

            return
        end
        if aC.rageRemote or bw then
            local by, bz = os.clock(), w(bv)

            if by - bs < bz then
                aC.rageStatus = ('等待 %.1f'):format(bz - (by - bs))

                return
            end

            aC.rageStatus = '开火'
            bs = by

            local bA = {}

            if bw then
                bA[1] = {part = bw}
            elseif aC.rageMulti then
                bA = bx
            else
                bA[1] = bx[1]
            end

            local bB = {}

            for bC, bD in ipairs(bA)do
                local bE = 1

                if aC.tapKill and (bD.hp and (bD.dmg and bD.dmg > 0)) then
                    bE = math.clamp(math.ceil(bD.hp / bD.dmg), 1, aC.maxTaps)
                end
                if aC.doubleTap and bE < 2 then
                    bE = 2
                end
                if bE > 1 then
                    bD.key = nil
                end

                for bF = 1, bE, 1 do
                    bB[#bB + 1] = bD
                end
            end

            local bC, bD = bz == 0 and (bv.Rounds or 1) or #bB, 0

            while bD < bC do
                local bE = bB[bD % #bB + 1]

                if (bv.Rounds or 0) <= aC.reloadAt and (aC.autoReload and aC.remoteReload) then
                    yU(bv)
                end
                if (bv.Rounds or 0) <= 0 then
                    break
                end
                if bE.player and bE.key then
                    aZ.expect(bE.player, bE.key, bE.raw)
                end

                xU(bv, bE.part, bw ~= nil or aC.wallbang, bE.pos)

                bD = bD + 1
            end

            if aC.doubleTap and (bD >= 2 and bz > 0) then
                bs = by + bz
            end
        elseif not aC.rapidFire and (not bv.IsShooting and not bv.IsFireHeld) then
            vU(false, bv)
        end
    end)
end
do
    local bi = 0

    aa.connect(O.Heartbeat, function()
        if not aC.rapidFire or m() then
            return
        end

        local bj = p()

        if not bj or not bj.Bullet or not bj.Properties then
            return
        end

        local bk, bl = bj.IsFireHeld == true, aC.rage and (aC.rageAutoFire and (bf ~= nil and not aC.rageRemote))

        if not (bk or bl) or (bj.Rounds or 0) <= 0 or bj.IsReloading then
            return
        end

        local bm = aC.rapidUnlimited and 0 or tT(bj) / math.max(aC.rapidMult, 1)

        if os.clock() - bi < bm then
            return
        end
        if bj.ShootDelayThread then
            pcall(task.cancel, bj.ShootDelayThread)
        end

        bj.ShootDelayThread = nil
        bj.IsShooting = false
        bj.NextShotDue = 0
        bi = os.clock()

        vU(bk, bj)
    end)
end
do
    local bi, bj = require(L.Classes.WeaponComponent.Classes.Viewmodel.Classes.Animation), nil

    bj = Q(bi.play, function(bk, bl, ...)
        local bm = bj(bk, bl, ...)

        if not aa.unloaded and (aC.instaReload and (bm and (type(bl) == 'string' and bl:find'^Reload'))) then
            pcall(function()
                bm:AdjustSpeed(aC.reloadSpeed)
            end)
        end

        return bm
    end)

    aa.connect(O.Heartbeat, function()
        if not aC.autoReload then
            return
        end

        local bk = p()
        local bl = bk and (bk.Capacity or 0) > 0 or workspace:GetAttribute'Gamemode' == 'Deathmatch'

        if bk and (bk.Bullet and (bk.Properties and ((bk.Rounds or 0) <= aC.reloadAt and (bl and ((bk.Rounds or 0) < (bk.Properties.Rounds or 0) and (not bk.IsReloading and not bk.IsShooting)))))) then
            if aC.remoteReload then
                yU(bk)
            else
                task.spawn(pcall, bk.reload, bk)
            end
        end
    end)
end
do
    local bi, bj = require(L.Components.Weapon.Classes.Bullet), nil

    bj = Q(bi.getTrueSpread, function(bk, ...)
        if not aa.unloaded and (aC.noSpread or bg ~= nil) then
            return 0
        end

        return bj(bk, ...)
    end)
end
do
    local bi = a2.Inventory and a2.Inventory.ShootWeapon

    if bi and type(bi.Send) == 'function' then
        local bj

        bj = Q(bi.Send, function(bk, ...)
            if aa.unloaded or type(bk) ~= 'table' or type(bk.Bullets) ~= 'table' then
                return bj(bk, ...)
            end
            if bk.__zamlblox then
                local bl = bk.__zamlblox

                bk.__zamlblox = nil

                pcall(function()
                    local bm = p()
                    local bn = bm and (bm.Properties and bm.Properties.Range) or 500

                    for bo, bp in ipairs(bk.Bullets)do
                        JT(bp.Origin, bp.Direction, bp.Hits or type(bl) == 'table' and bl[bo] or {}, bn)
                    end
                end)

                return bj(bk, ...)
            end

            do
                local bl = bk.Bullets[1]

                if type(bl) == 'table' then
                    local bm = bl.Hits == nil

                    if bm ~= a7.server then
                        a7.setServerHits(bm)
                    end
                end
            end

            pcall(function()
                local bl = p()
                local bm = bl and bl.Properties or {}
                local bn, bo, bp = bm.Range or 500, uT(bm), bg

                if not bp and aC.silentAim then
                    bp = aT()
                end

                local bq, br = U(), bp ~= nil or aH.active

                for bs, bt in ipairs(bk.Bullets)do
                    local bu

                    if br then
                        local bv = not a7.server and (bp ~= nil and (bp == bg and bh)) or nil
                        local bw, bx, by = (bp ~= nil and bp == bg) and (not bv and EU(bp) or LT()) or bq.Position, nil, nil

                        if bv then
                            bx = (bv - bw).Unit
                            by = jT(bw, bv, bp, bn, bo, aC.wallbang) or {}
                        else
                            bx = bp and (zU(bp) - bw).Unit or bq.LookVector
                            by = DT(bw, bx, bn, bo, bp, aC.wallbang and bp ~= nil)
                        end

                        bt.Origin, bt.Direction = bw, bx

                        if a7.server then
                            bu = by
                        else
                            bt.Hits = kT(bw, by)
                        end
                    elseif a7.server then
                        if typeof(bt.Origin) == 'Vector3' and (typeof(bt.Direction) == 'Vector3' and bt.Direction.Magnitude > 0) then
                            bu = DT(bt.Origin, bt.Direction.Unit, bn, bo, nil, false)
                        end
                    elseif aC.penMod and (typeof(bt.Origin) == 'Vector3' and (typeof(bt.Direction) == 'Vector3' and bt.Direction.Magnitude > 0)) then
                        bt.Hits = kT(bt.Origin, DT(bt.Origin, bt.Direction.Unit, bn, bo, nil, false))
                    end
                    if bt.Origin and bt.Direction then
                        JT(bt.Origin, bt.Direction, bu or bt.Hits or {}, bn)
                    end
                end
            end)

            return bj(bk, ...)
        end)
    end
end
do
    local bi = Instance.new'Folder'

    bi.Name = 'ZamlbloxESP'
    bi.Parent = aL

    local bj = Instance.new'Frame'

    bj.Name = 'ESP2D'
    bj.Size = UDim2.fromScale(1, 1)
    bj.BackgroundTransparency = 1
    bj.Parent = aL

    local bk, bl, bm, bn, bo, bp = {}, Color3.new(0, 0, 0), Color3.fromRGB(90, 255, 110), Color3.fromRGB(255, 60, 60), Color3.fromRGB(90, 170, 255), {
        {
            'Head',
            'UpperTorso',
        },
        {
            'UpperTorso',
            'LowerTorso',
        },
        {
            'UpperTorso',
            'LeftUpperArm',
        },
        {
            'LeftUpperArm',
            'LeftLowerArm',
        },
        {
            'LeftLowerArm',
            'LeftHand',
        },
        {
            'UpperTorso',
            'RightUpperArm',
        },
        {
            'RightUpperArm',
            'RightLowerArm',
        },
        {
            'RightLowerArm',
            'RightHand',
        },
        {
            'LowerTorso',
            'LeftUpperLeg',
        },
        {
            'LeftUpperLeg',
            'LeftLowerLeg',
        },
        {
            'LeftLowerLeg',
            'LeftFoot',
        },
        {
            'LowerTorso',
            'RightUpperLeg',
        },
        {
            'RightUpperLeg',
            'RightLowerLeg',
        },
        {
            'RightLowerLeg',
            'RightFoot',
        },
    }

    local function q(bq, br, bs)
        local bt = Instance.new'Frame'

        bt.BorderSizePixel = 0
        bt.BackgroundColor3 = bs or bl
        bt.Visible = false
        bt.ZIndex = br
        bt.Parent = bq

        return bt
    end
    local function v(bq, br)
        local bs = q(bq, br)

        bs.AnchorPoint = Vector2.new(0.5, 0.5)

        return bs
    end
    local function K(bq)
        local br = Instance.new'TextLabel'

        br.BackgroundTransparency = 1
        br.Font = Enum.Font.GothamBold
        br.TextStrokeTransparency = 0.35
        br.TextStrokeColor3 = bl
        br.AnchorPoint = Vector2.new(0.5, 0)
        br.Visible = false
        br.ZIndex = 4
        br.Parent = bq

        return br
    end
    local function N(bq, br, bs, bt, bu)
        bq.Position = UDim2.fromOffset(br, bs)
        bq.Size = UDim2.fromOffset(bt, bu)
        bq.Visible = true
    end
    local function c(bq, br, bs, bt, bu, bv, bw)
        local bx, by = bt - br, bu - bs

        bq.Position = UDim2.fromOffset((br + bt) / 2, (bs + bu) / 2)
        bq.Size = UDim2.fromOffset(math.sqrt(bx * bx + by * by), bv)
        bq.Rotation = math.deg(math.atan2(by, bx))
        bq.BackgroundColor3 = bw
        bq.Visible = true
    end
    local function C(bq)
        local br = bk[bq]

        if br then
            br.highlight:Destroy()
            br.root:Destroy()
            br.outer:Destroy()

            bk[bq] = nil
        end
    end
    local function Q()
        for bq in pairs(bk)do
            C(bq)
        end
    end
    local function b(bq, br)
        C(bq)

        local bs = Instance.new'Highlight'

        bs.OutlineTransparency = 0
        bs.Adornee = br
        bs.Parent = bi

        local bt = Instance.new'Frame'

        bt.Size = UDim2.fromScale(1, 1)
        bt.BackgroundTransparency = 1
        bt.Visible = false
        bt.Parent = bj

        local bu = Instance.new'Frame'

        bu.Size = UDim2.fromScale(1, 1)
        bu.BackgroundTransparency = 1
        bu.Parent = bj

        local bv = {
            highlight = bs,
            root = bt,
            outer = bu,
            char = br,
            vis = false,
            visAt = 0,
        }

        bv.fill = q(bt, 1)
        bv.fill.BackgroundTransparency = 0.82
        bv.boxOut, bv.box = {}, {}

        for bw = 1, 8, 1 do
            bv.boxOut[bw] = q(bt, 2)
            bv.box[bw] = q(bt, 3)
        end

        bv.hpBack, bv.hpBar = q(bt, 2), q(bt, 3)
        bv.arBack, bv.arBar = q(bt, 2), q(bt, 3, bo)
        bv.hpText = K(bt)
        bv.hpText.AnchorPoint = Vector2.new(1, 0.5)
        bv.name, bv.weapon, bv.dist = K(bt), K(bt), K(bt)
        bv.flags = K(bt)
        bv.flags.AnchorPoint = Vector2.new(0, 0)
        bv.flags.RichText = true
        bv.flags.TextXAlignment = Enum.TextXAlignment.Left
        bv.flags.TextYAlignment = Enum.TextYAlignment.Top
        bv.bones = {}

        for bw = 1, #bp, 1 do
            bv.bones[bw] = v(bt, 2)
        end

        bv.headDot = q(bt, 3)
        bv.headDot.AnchorPoint = Vector2.new(0.5, 0.5)
        bv.headDot.BackgroundTransparency = 1
        (Instance.new('UICorner', bv.headDot)).CornerRadius = UDim.new(1, 0)
        bv.headStroke = Instance.new('UIStroke', bv.headDot)
        bv.headStroke.Thickness = 1
        bv.snapOut, bv.snap = v(bu, 1), v(bu, 2)
        bv.arrow = {
            v(bu, 3),
            v(bu, 3),
        }

        local bw = {}

        local function N(bx, by, bz)
            bw[#bw + 1] = {bx, by, bz}
        end

        N(bv.fill, 'BackgroundTransparency', 0.82)

        for bx = 1, 8, 1 do
            N(bv.boxOut[bx], 'BackgroundTransparency', 0)
            N(bv.box[bx], 'BackgroundTransparency', 0)
        end

        for bx, by in ipairs{
            bv.hpBack,
            bv.hpBar,
            bv.arBack,
            bv.arBar,
            bv.snap,
            bv.arrow[1],
            bv.arrow[2],
        }do
            N(by, 'BackgroundTransparency', 0)
        end

        N(bv.snapOut, 'BackgroundTransparency', 0.5)

        for bx, by in ipairs{
            bv.hpText,
            bv.name,
            bv.weapon,
            bv.dist,
            bv.flags,
        }do
            N(by, 'TextTransparency', 0)
            N(by, 'TextStrokeTransparency', 0.35)
        end
        for bx, by in ipairs(bv.bones)do
            N(by, 'BackgroundTransparency', 0)
        end

        N(bv.headStroke, 'Transparency', 0)

        bv.fade, bv.alpha, bv.fadeApplied = bw, 0, -1
        bk[bq] = bv

        return bv
    end
    local function a(bq)
        local br = 1 - bq.alpha

        if br == bq.fadeApplied then
            return
        end

        bq.fadeApplied = br

        for bs, bt in ipairs(bq.fade)do
            bt[1][bt[2] ] = bt[3] + (1 - bt[3]) * br
        end
    end

    aa.connect(u.PlayerRemoving, C)
    aa.onUnload(Q)

    local function T(bq, br)
        local bs = bq:GetAttribute'CurrentEquipped'

        if bs ~= br.eqRaw then
            br.eqRaw = bs

            local bt, bu = pcall(ar.JSONDecode, ar, type(bs) == 'string' and bs or '')

            br.eqName = (bt and (type(bu) == 'table' and type(bu.Name) == 'string')) and bu.Name or nil
        end

        return br.eqName
    end
    local function w(bq, br)
        local bs = bq:GetAttribute'Armor'

        if bs ~= br.arRaw then
            br.arRaw = bs

            local bt, bu = pcall(ar.JSONDecode, ar, type(bs) == 'string' and bs or '')

            br.arValue = bt and (type(bu) == 'table' and tonumber(bu.Health)) or 0
            br.arHelmet = bt and (type(bu) == 'table' and (type(bu.Type) == 'string' and bu.Type:find'Helmet' ~= nil))
        end

        return br.arValue or 0
    end
    local function e(bq, br, bs, bt, bu, bv)
        local bw = aC.espBoxStyle == 'Full' and 0.5 or 0.25
        local bx, by = math.ceil(bt * bw), math.ceil(bu * bw)
        local bz = {
            {
                br,
                bs,
                bx,
                1,
            },
            {
                br,
                bs,
                1,
                by,
            },
            {
                (br + bt) - bx,
                bs,
                bx,
                1,
            },
            {
                (br + bt) - 1,
                bs,
                1,
                by,
            },
            {
                br,
                (bs + bu) - 1,
                bx,
                1,
            },
            {
                br,
                (bs + bu) - by,
                1,
                by,
            },
            {
                (br + bt) - bx,
                (bs + bu) - 1,
                bx,
                1,
            },
            {
                (br + bt) - 1,
                (bs + bu) - by,
                1,
                by,
            },
        }

        for bA = 1, 8, 1 do
            local bB = bz[bA]

            N(bq.boxOut[bA], bB[1] - 1, bB[2] - 1, bB[3] + 2, bB[4] + 2)
            N(bq.box[bA], bB[1], bB[2], bB[3], bB[4])

            bq.box[bA].BackgroundColor3 = bv
        end
    end
    local function o(bq, br, bs, bt, bu, bv, bw)
        local bx = br.Head
        local by = br:FindFirstChild'HumanoidRootPart' or bx
        local bz, bA = bx.Position, by.Position
        local bB = (bz - bu).Magnitude

        if bB > aC.espMaxDist and aC.espMaxDist < 3000 then
            bs.root.Visible, bs.outer.Visible, bs.highlight.Enabled = false, false, false

            return
        end
        if aC.espVisCheck and (not bt and not bs.dormant) then
            if bw - bs.visAt > 0.12 then
                bs.visAt = bw
                aU.FilterDescendantsInstances = {
                    _.Character,
                    at,
                }

                local bC = workspace:Raycast(bu, bz - bu, aU)

                bs.vis = bC == nil or bC.Instance:IsDescendantOf(br)
            end
        else
            bs.vis = false
        end

        local bC

        if aC.espColorMode == 'Team Side' then
            local bD = bq:GetAttribute'Team'

            bC = bD == 'Terrorists' and aC.espTColor or bD == 'Counter-Terrorists' and aC.espCTColor or bt and aC.espTeamColor or aC.espEnemyColor
        elseif aC.espColorMode == 'Player Color' then
            local bD = bq:GetAttribute'CompetitivePlayerColor'

            bC = typeof(bD) == 'Color3' and bD or bt and aC.espTeamColor or aC.espEnemyColor
        else
            bC = bt and aC.espTeamColor or aC.espEnemyColor
        end
        if bs.vis then
            bC = aC.espVisColor
        end
        if bs.dormant then
            bC = Color3.fromRGB(150, 150, 160)
        end

        local bD, bE, bF, bG = bs.highlight, aC.espFill, bC, aC.espChamsMode

        if bG == 'Outline' then
            bE = 1
        elseif bG == 'Solid' then
            bE = 0
        elseif bG == 'Pulse' then
            bE = 0.5 + 0.38 * math.sin(bw * 4.5)
        elseif bG == 'Rainbow' then
            bF = Color3.fromHSV((bw * 0.25) % 1, 0.85, 1)
        elseif bG == 'Health' then
            local bH = math.clamp(tonumber(br:GetAttribute'Health') or 100, 0, 100)

            bF = bn:Lerp(bm, bH / 100)
        end

        local bH = 1 - bs.alpha

        bD.Enabled = aC.espChams and not bs.dormant
        bD.DepthMode = aC.espChamsOccluded and Enum.HighlightDepthMode.Occluded or Enum.HighlightDepthMode.AlwaysOnTop
        bD.FillColor, bD.OutlineColor = bF, bF
        bD.FillTransparency = bE + (1 - bE) * bH
        bD.OutlineTransparency = bH

        local bI, bJ, bK = bA.Y - 3, br:FindFirstChild'LeftFoot', br:FindFirstChild'RightFoot'

        if bJ and bK then
            bI = math.min(bJ.Position.Y, bK.Position.Y) - bJ.Size.Y / 2
        end

        local bL, bM = at:WorldToViewportPoint(Vector3.new(bA.X, (bz.Y + bx.Size.Y / 2) + 0.25, bA.Z)), at:WorldToViewportPoint(Vector3.new(bA.X, bI, bA.Z))
        local bN = bM.Y - bL.Y
        local bO, bP = bN * 0.52, (bL.X + bM.X) / 2
        local bQ = bL.Z > 0 and (bM.Z > 0 and (bN > 2 and (bP + bO / 2 > 0 and (bP - bO / 2 < bv.X and (bM.Y > 0 and bL.Y < bv.Y)))))

        bs.outer.Visible = true

        local bR = aC.espArrows and not bQ

        bs.arrow[1].Visible, bs.arrow[2].Visible = bR, bR

        if bR then
            local bS = at.CFrame:PointToObjectSpace(bA)
            local bU, bV = bS.X, -bS.Y
            local bW = math.sqrt(bU * bU + bV * bV)

            if bW < 0.001 then
                bU, bV, bW = 0, 1, 1
            end

            local bX = math.atan2(bV / bW, bU / bW)
            local bY, bZ = bv.X / 2 + math.cos(bX) * aC.espArrowRadius, bv.Y / 2 + math.sin(bX) * aC.espArrowRadius

            for b_ = 1, 2, 1 do
                local b0 = (bX + math.pi) + (b_ == 1 and 0.5 or -0.5)

                c(bs.arrow[b_], bY, bZ, bY + math.cos(b0) * aC.espArrowSize, bZ + math.sin(b0) * aC.espArrowSize, 2, bC)
            end
        end

        local bS = aC.espSnap and bQ

        bs.snap.Visible, bs.snapOut.Visible = bS, bS

        if bS then
            local bU = aC.espSnapFrom == 'Top' and 0 or aC.espSnapFrom == 'Center' and bv.Y / 2 or bv.Y

            c(bs.snapOut, bv.X / 2, bU, bP, bM.Y, 3, bl)

            bs.snapOut.BackgroundTransparency = 0.5

            c(bs.snap, bv.X / 2, bU, bP, bM.Y, 1, bC)
        end

        bs.root.Visible = bQ

        if not bQ then
            return
        end

        local bU, bV = math.floor(bP - bO / 2), math.floor(bL.Y)

        bO, bN = math.floor(bO), math.floor(bN)

        if aC.espBox then
            e(bs, bU, bV, bO, bN, bC)
        else
            for bW = 1, 8, 1 do
                bs.boxOut[bW].Visible, bs.box[bW].Visible = false, false
            end
        end

        bs.fill.Visible = aC.espBoxFill

        if aC.espBoxFill then
            N(bs.fill, bU, bV, bO, bN)

            bs.fill.BackgroundColor3 = bC
        end

        local bW = math.clamp(tonumber(br:GetAttribute'Health') or 100, 0, 100)

        bs.hpBack.Visible, bs.hpBar.Visible = aC.espHealth, aC.espHealth
        bs.hpText.Visible = aC.espHealth and (aC.espHealthText and bW < 100)

        if aC.espHealth then
            local bX = math.max(math.floor((bN * bW) / 100), 1)

            N(bs.hpBack, bU - 6, bV - 1, 4, bN + 2)
            N(bs.hpBar, bU - 5, (bV + bN) - bX, 2, bX)

            bs.hpBar.BackgroundColor3 = bn:Lerp(bm, bW / 100)

            if bs.hpText.Visible then
                bs.hpText.Position = UDim2.fromOffset(bU - 8, (bV + bN) - bX)
                bs.hpText.Size = UDim2.fromOffset(30, 10)
                bs.hpText.TextXAlignment = Enum.TextXAlignment.Right
                bs.hpText.TextSize = math.max(aC.espTextSize - 2, 9)
                bs.hpText.TextColor3 = Color3.new(1, 1, 1)
                bs.hpText.Text = tostring(math.floor(bW + 0.5))
            end
        end

        local bX, bY = (bV + bN) + 2, aC.espArmor and w(bq, bs) or 0
        local bZ = aC.espArmor and bY > 0

        bs.arBack.Visible, bs.arBar.Visible = bZ, bZ

        if bZ then
            N(bs.arBack, bU - 1, bX, bO + 2, 4)
            N(bs.arBar, bU, bX + 1, math.max(math.floor((bO * math.clamp(bY, 0, 100)) / 100), 1), 2)

            bX = bX + 5
        end

        local b_ = aC.espTextSize

        bs.name.Visible = aC.espNames

        if aC.espNames then
            bs.name.Position = UDim2.fromOffset(bP, (bV - b_) - 4)
            bs.name.Size = UDim2.fromOffset(200, b_ + 2)
            bs.name.TextSize, bs.name.TextColor3 = b_, bs.dormant and bC or Color3.new(1, 1, 1)
            bs.name.Text = bs.dormant and ('%s  %.0f 秒前'):format(bq.DisplayName, bw - (bs.dormantAt or bw)) or bq.DisplayName
        end

        local b0 = aC.espWeapon and T(bq, bs)

        bs.weapon.Visible = b0 ~= nil and b0 ~= false

        if bs.weapon.Visible then
            bs.weapon.Position = UDim2.fromOffset(bP, bX)
            bs.weapon.Size = UDim2.fromOffset(200, b_ + 2)
            bs.weapon.TextSize, bs.weapon.TextColor3, bs.weapon.Text = b_, bC, b0
            bX = (bX + b_) + 1
        end

        bs.dist.Visible = aC.espDistance

        if aC.espDistance then
            bs.dist.Position = UDim2.fromOffset(bP, bX)
            bs.dist.Size = UDim2.fromOffset(200, b_ + 2)
            bs.dist.TextSize, bs.dist.TextColor3 = math.max(b_ - 1, 9), Color3.fromRGB(210, 210, 215)
            bs.dist.Text = math.floor(bB * 0.28) .. 'm'
        end

        bs.flags.Visible = aC.espFlags

        if aC.espFlags then
            local b1, b2 = {}, w(bq, bs)

            if b2 > 0 then
                b1[#b1 + 1] = '<font color="#6FB4FF">' .. ((bs.arHelmet and '头甲' or '护甲') .. '</font>')
            end

            local b3 = tonumber(bq:GetAttribute'Money')

            if b3 then
                b1[#b1 + 1] = '<font color="#7CE38B">$' .. (math.floor(b3) .. '</font>')
            end
            if (tonumber(bq:GetAttribute'ScopeIncrement') or 0) > 0 then
                b1[#b1 + 1] = '<font color="#5CE1E6">倍镜</font>'
            end
            if bq:GetAttribute'HasDefuseKit' == true then
                b1[#b1 + 1] = '<font color="#C9A6FF">拆弹器</font>'
            end
            if bq:GetAttribute'IsCrouching' == true then
                b1[#b1 + 1] = '<font color="#D0D0D8">蹲下</font>'
            end
            if t(br) then
                b1[#b1 + 1] = '<font color="#FFD35C">无敌</font>'
            end
            if type(bq) == 'table' and bq.IsBot then
                b1[#b1 + 1] = '<font color="#9A9AA5">人机</font>'
            end

            local b4 = math.max(b_ - 2, 9)

            bs.flags.Position = UDim2.fromOffset((bU + bO) + 4, bV - 1)
            bs.flags.Size = UDim2.fromOffset(90, #b1 * (b4 + 1) + 2)
            bs.flags.TextSize = b4
            bs.flags.TextColor3 = Color3.new(1, 1, 1)
            bs.flags.Text = table.concat(b1, ' ')
        end

        bs.headDot.Visible = aC.espHeadDot

        if aC.espHeadDot then
            local b1, b2 = at:WorldToViewportPoint(bz), math.max(math.floor(bN * 0.13), 4)

            bs.headDot.Position = UDim2.fromOffset(b1.X, b1.Y)
            bs.headDot.Size = UDim2.fromOffset(b2, b2)
            bs.headStroke.Color = bC
        end

        for b1, b2 in ipairs(bp)do
            local b3, b4, b5 = bs.bones[b1], aC.espSkeleton and br:FindFirstChild(b2[1]), aC.espSkeleton and br:FindFirstChild(b2[2])

            if b4 and b5 then
                local b6, b7 = at:WorldToViewportPoint(b4.Position), at:WorldToViewportPoint(b5.Position)

                if b6.Z > 0 and b7.Z > 0 then
                    c(b3, b6.X, b6.Y, b7.X, b7.Y, 1, bC)
                else
                    b3.Visible = false
                end
            else
                b3.Visible = false
            end
        end
    end

    aa.connect(O.RenderStepped, function(bq)
        if not aC.esp then
            if next(bk) then
                Q()
            end

            return
        end

        local br, bs, bt = (U()).Position, at.ViewportSize, os.clock()

        for bu, bv in ipairs(aa.entities())do
            local bw = bv ~= _ and k(bv)
            local bx = bv ~= _ and (not bw or aC.espTeam)
            local by, bz = bx and F(bv), false

            if not by and (bx and (not bw and aC.espDormant)) then
                local bA, bB = bv.Character, bk[bv]

                if bA and (bB and (bB.char == bA and (not bA:IsDescendantOf(workspace) and (not bA:GetAttribute'Dead' and (bv:GetAttribute'Dead' == false and bA:FindFirstChild'Head'))))) then
                    bB.dormantAt = bB.dormantAt or bt

                    if bt - bB.dormantAt <= aC.espDormantTime then
                        by, bz = bA, true
                    end
                end
            end

            local bA, bB = bk[bv], 1

            if by then
                if not bA or bA.char ~= by then
                    bA = b(bv, by)
                end
                if not bz then
                    bA.dormantAt = nil
                end

                bA.dormant = bz
            elseif bA and (bx and (bA.char and (bA.char:FindFirstChild'Head' and (bA.char:IsDescendantOf(workspace) or (bA.alpha or 0) > 0)))) then
                bA.goneAt = bA.goneAt or bt

                if bt - bA.goneAt > 3 then
                    C(bv)

                    bA = nil
                else
                    by, bB = bA.char, 0
                    bA.dormant = false
                end
            else
                C(bv)

                bA = nil
            end
            if bA and by then
                if bB == 1 then
                    bA.goneAt = nil
                end
                if aC.espFade <= 0 then
                    bA.alpha = bB
                elseif bA.alpha < bB then
                    bA.alpha = math.min(bA.alpha + bq / aC.espFade, bB)
                else
                    bA.alpha = math.max(bA.alpha - bq / aC.espFade, bB)
                end
                if bB == 0 and bA.alpha <= 0 then
                    bA.root.Visible, bA.outer.Visible, bA.highlight.Enabled = false, false, false
                else
                    local bC = pcall(o, bv, by, bA, bw, br, bs, bt)

                    if not bC then
                        bA.root.Visible, bA.outer.Visible = false, false
                    end

                    a(bA)
                end
            end
        end

        local bu = aa.entities()

        for bv in pairs(bk)do
            if not table.find(bu, bv) then
                C(bv)
            end
        end
    end)
end

local bi = ad:Tab{
    Title = '战斗',
    Icon = 'target',
}

bi:Section{
    Title = '官方社区',
}

bi:Button{
    Title = '复制官方QQ群号：1125176583',
    Callback = function()
        local ok = pcall(function()
            local fn = setclipboard or toclipboard
            if not fn then
                error('没有剪贴板函数')
            end
            fn('1125176583')
        end)

        ac:Notify{
            Title = '官方QQ群',
            Content = ok and '群号 1125176583 已复制到剪贴板' or '复制失败，请手动复制：1125176583',
            Duration = 3,
        }
    end,
}
bi:Section{
    Title = '静默自瞄',
}

do
    local bj = bi:Toggle{
        Title = '静默自瞄',
        Value = false,
        Flag = 'silentAim',
        Callback = function(bj)
            aC.silentAim = bj
        end,
    }

    ak.register('Silent Aim', bj, {
        kind = 'toggle',
        title = '静默自瞄',
        isActive = function()
            return aC.silentAim
        end,
        setState = function(bk)
            aC.silentAim = bk

            pcall(function()
                bj:Set(bk)
            end)
        end,
    })
end

bi:Slider{
    Title = '视场半径（FOV）',
    Value = {
        Min = 10,
        Max = 600,
        Default = 120,
    },
    Flag = 'fovRadius',
    Callback = function(bj)
        aC.fov = bj
    end,
}
bi:Toggle{
    Title = '显示视场圆圈',
    Value = true,
    Flag = 'showFov',
    Callback = function(bj)
        aC.showFov = bj
    end,
}
bi:Colorpicker{
    Title = '视场颜色',
    Default = aC.fovColor,
    Flag = 'fovColor',
    Callback = function(bj)
        aC.fovColor = bj
    end,
}
bi:Dropdown{
    Title = '瞄准部位',
    Values = {
        'Head',
        'HumanoidRootPart',
        'Closest to Crosshair',
        'Random',
    },
    Value = 'Head',
    Flag = 'aimPart',
    Callback = function(bj)
        aC.aimPart = type(bj) == 'table' and bj[1] or bj
    end,
}
bi:Toggle{
    Title = '墙体检测',
    Value = true,
    Flag = 'wallCheck',
    Callback = function(bj)
        aC.wallCheck = bj
    end,
}
bi:Toggle{
    Title = '队伍检测',
    Value = true,
    Flag = 'teamCheck',
    Callback = function(bj)
        aC.teamCheck = bj
    end,
}
bi:Section{
    Title = '枪械修改',
}

do
    local bj = bi:Toggle{
        Title = '无扩散',
        Value = false,
        Flag = 'noSpread',
        Callback = function(bj)
            aC.noSpread = bj
        end,
    }

    ak.register('No Spread', bj, {
        kind = 'toggle',
        title = '无扩散',
        isActive = function()
            return aC.noSpread
        end,
        setState = function(bk)
            aC.noSpread = bk

            pcall(function()
                bj:Set(bk)
            end)
        end,
    })
end
do
    local bj = bi:Toggle{
        Title = '无后坐力',
        Value = false,
        Flag = 'noRecoil',
        Callback = function(bj)
            aC.noRecoil = bj

            if bj then
                task.spawn(pcall, av.resetWeaponRecoil)
            end
        end,
    }

    ak.register('No Recoil', bj, {
        kind = 'toggle',
        title = '无后坐力',
        isActive = function()
            return aC.noRecoil
        end,
        setState = function(bk)
            aC.noRecoil = bk

            if bk then
                task.spawn(pcall, av.resetWeaponRecoil)
            end

            pcall(function()
                bj:Set(bk)
            end)
        end,
    })
end

local bj = ad:Tab{
    Title = 'rage',
    Icon = 'flame',
}

bj:Section{
    Title = 'Ragebot',
}

do
    local bk = bj:Toggle{
        Title = 'Ragebot',
        Value = false,
        Flag = 'rage',
        Callback = function(bk)
            aC.rage = bk
        end,
    }

    ak.register('Ragebot', bk, {
        kind = 'toggle',
        title = 'Ragebot',
        isActive = function()
            return aC.rage
        end,
        setState = function(bl)
            aC.rage = bl

            pcall(function()
                bk:Set(bl)
            end)
        end,
    })
end

bj:Toggle{
    Title = '自动开火',
    Value = true,
    Flag = 'rageAutoFire',
    Callback = function(bk)
        aC.rageAutoFire = bk
    end,
}
bj:Toggle{
    Title = '穿墙检测',
    Value = true,
    Flag = 'rageAutowall',
    Callback = function(bk)
        aC.rageAutowall = bk
    end,
}
bj:Dropdown{
    Title = '命中框',
    Values = {
        'Head',
        'Body',
        'Multipoint',
        'Full Body',
    },
    Value = 'Head',
    Flag = 'rageHitbox',
    Callback = function(bk)
        aC.rageHitbox = type(bk) == 'table' and bk[1] or bk
    end,
}
bj:Dropdown{
    Title = '目标选择',
    Values = {
        'Distance',
        'Crosshair',
        'Lowest HP',
    },
    Value = 'Distance',
    Flag = 'rageTargetMode',
    Callback = function(bk)
        aC.rageTargetMode = type(bk) == 'table' and bk[1] or bk
    end,
}
bj:Toggle{
    Title = '致死时优先身体',
    Value = true,
    Flag = 'preferBodyLethal',
    Callback = function(bk)
        aC.preferBodyLethal = bk
    end,
}
bj:Toggle{
    Title = '多目标',
    Value = false,
    Flag = 'rageMulti',
    Callback = function(bk)
        aC.rageMulti = bk
    end,
}
bj:Slider{
    Title = '扫描频率（Hz）',
    Value = {
        Min = 5,
        Max = 60,
        Default = 30,
    },
    Flag = 'rageScanHz',
    Callback = function(bk)
        aC.rageScanHz = bk
    end,
}
bj:Slider{
    Title = '最小伤害',
    Value = {
        Min = 1,
        Max = 100,
        Default = 20,
    },
    Flag = 'minDmg',
    Callback = function(bk)
        aC.minDmg = bk
    end,
}

do
    local bk = bj:Toggle{
        Title = '最小伤害覆盖',
        Value = false,
        Flag = 'minDmgOverride',
        Callback = function(bk)
            aC.minDmgOverride = bk
        end,
    }

    ak.register('Min Dmg Override', bk, {
        kind = 'toggle',
        title = '最小伤害覆盖',
        isActive = function()
            return aC.minDmgOverride
        end,
        setState = function(bl)
            aC.minDmgOverride = bl

            pcall(function()
                bk:Set(bl)
            end)
        end,
    })
end

bj:Slider{
    Title = '覆盖伤害值',
    Value = {
        Min = 1,
        Max = 100,
        Default = 5,
    },
    Flag = 'minDmgOverrideValue',
    Callback = function(bk)
        aC.minDmgOverrideValue = bk
    end,
}
bj:Section{
    Title = '反自瞄',
}

do
    local bk = bj:Toggle{
        Title = '反自瞄',
        Value = false,
        Flag = 'aa',
        Callback = function(bk)
            aC.aa = bk
        end,
    }

    ak.register('Anti-Aim', bk, {
        kind = 'toggle',
        title = '反自瞄',
        isActive = function()
            return aC.aa
        end,
        setState = function(bl)
            aC.aa = bl

            pcall(function()
                bk:Set(bl)
            end)
        end,
    })
end

bj:Dropdown{
    Title = '偏航基准',
    Values = {
        'View',
        'At Targets',
    },
    Value = 'View',
    Flag = 'aaBase',
    Callback = function(bk)
        aC.aaBase = type(bk) == 'table' and bk[1] or bk
    end,
}

do
    local bk = {}

    for bl, bm in ipairs{
        'Left',
        'Right',
        'Back',
    }do
        local bn

        local function A(bo)
            if bo then
                aC.aaManual = bm

                for bp, bq in pairs(bk)do
                    if bp ~= bm then
                        pcall(function()
                            bq:Set(false)
                        end)
                    end
                end
            elseif aC.aaManual == bm then
                aC.aaManual = nil
            end
        end

        bn = bj:Toggle{
            Title = '手动' .. (bm == 'Left' and '左转' or bm == 'Right' and '右转' or '后退'),
            Value = false,
            Callback = A,
        }
        bk[bm] = bn

        ak.register('AA ' .. bm, bn, {
            kind = 'toggle',
            title = '反自瞄 ' .. (bm == 'Left' and '左转' or bm == 'Right' and '右转' or '后退'),
            isActive = function()
                return aC.aaManual == bm
            end,
            setState = function(bo)
                A(bo)
                pcall(function()
                    bn:Set(bo)
                end)
            end,
        })
    end
end

bj:Dropdown{
    Title = '偏航',
    Values = {
        'Backwards',
        'Sideways',
        'Spin',
        'Jitter',
    },
    Value = 'Backwards',
    Flag = 'aaYaw',
    Callback = function(bk)
        aC.aaYaw = type(bk) == 'table' and bk[1] or bk
    end,
}
bj:Slider{
    Title = '旋转速度',
    Value = {
        Min = 5,
        Max = 90,
        Default = 30,
    },
    Flag = 'aaSpin',
    Callback = function(bk)
        aC.aaSpin = bk
    end,
}
bj:Slider{
    Title = '抖动范围',
    Value = {
        Min = 5,
        Max = 90,
        Default = 60,
    },
    Flag = 'aaJitter',
    Callback = function(bk)
        aC.aaJitter = bk
    end,
}
bj:Slider{
    Title = '抖动延迟（tick）',
    Value = {
        Min = 1,
        Max = 64,
        Default = 1,
    },
    Flag = 'aaJitterDelay',
    Callback = function(bk)
        aC.aaJitterDelay = bk
    end,
}
bj:Dropdown{
    Title = '俯仰',
    Values = {
        'None',
        'Down',
        'Up',
        'Jitter',
    },
    Value = 'Down',
    Flag = 'aaPitch',
    Callback = function(bk)
        aC.aaPitch = type(bk) == 'table' and bk[1] or bk
    end,
}
bj:Toggle{
    Title = '开火时禁用',
    Value = true,
    Flag = 'aaOffShot',
    Callback = function(bk)
        aC.aaOffShot = bk
    end,
}
bj:Section{
    Title = '武器',
}
bj:Toggle{
    Title = '自动换弹',
    Value = false,
    Flag = 'autoReload',
    Callback = function(bk)
        aC.autoReload = bk
    end,
}
bj:Slider{
    Title = '何时换弹',
    Value = {
        Min = 0,
        Max = 10,
        Default = 1,
    },
    Flag = 'reloadAt',
    Callback = function(bk)
        aC.reloadAt = bk
    end,
}
bj:Toggle{
    Title = '远程换弹',
    Value = false,
    Flag = 'remoteReload',
    Callback = function(bk)
        aC.remoteReload = bk
    end,
}
bj:Toggle{
    Title = '瞬间换弹',
    Value = false,
    Flag = 'instaReload',
    Callback = function(bk)
        aC.instaReload = bk
    end,
}
bj:Slider{
    Title = '换弹速度',
    Value = {
        Min = 1,
        Max = 20,
        Default = 3,
    },
    Flag = 'reloadSpeed',
    Callback = function(bk)
        aC.reloadSpeed = bk
    end,
}

local bk = ad:Tab{
    Title = '视觉',
    Icon = 'sparkles',
}

bk:Section{
    Title = '透视（ESP）',
}

do
    local bl = bk:Toggle{
        Title = '启用透视',
        Value = false,
        Flag = 'esp',
        Callback = function(bl)
            aC.esp = bl
        end,
    }

    ak.register('ESP', bl, {
        kind = 'toggle',
        title = '透视',
        isActive = function()
            return aC.esp
        end,
        setState = function(bm)
            aC.esp = bm

            pcall(function()
                bl:Set(bm)
            end)
        end,
    })
end

bk:Colorpicker{
    Title = '敌人颜色',
    Default = aC.espEnemyColor,
    Flag = 'espEnemyColor',
    Callback = function(bl)
        aC.espEnemyColor = bl
    end,
}
bk:Dropdown{
    Title = '颜色模式',
    Values = {
        'Enemy / Teammate',
        'Team Side',
        'Player Color',
    },
    Value = 'Enemy / Teammate',
    Flag = 'espColorMode',
    Callback = function(bl)
        aC.espColorMode = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Colorpicker{
    Title = '恐怖分子颜色',
    Default = aC.espTColor,
    Flag = 'espTColor',
    Callback = function(bl)
        aC.espTColor = bl
    end,
}
bk:Colorpicker{
    Title = '反恐精英颜色',
    Default = aC.espCTColor,
    Flag = 'espCTColor',
    Callback = function(bl)
        aC.espCTColor = bl
    end,
}
bk:Slider{
    Title = '淡出时间 (秒)',
    Value = {
        Min = 0,
        Max = 1.5,
        Default = 0.35,
    },
    Step = 0.05,
    Flag = 'espFade',
    Callback = function(bl)
        aC.espFade = bl
    end,
}
bk:Toggle{
    Title = '可见检测颜色',
    Value = false,
    Flag = 'espVisCheck',
    Callback = function(bl)
        aC.espVisCheck = bl
    end,
}
bk:Colorpicker{
    Title = '可见颜色',
    Default = aC.espVisColor,
    Flag = 'espVisColor',
    Callback = function(bl)
        aC.espVisColor = bl
    end,
}
bk:Toggle{
    Title = '显示队友',
    Value = false,
    Flag = 'espTeam',
    Callback = function(bl)
        aC.espTeam = bl
    end,
}
bk:Colorpicker{
    Title = '队友颜色',
    Default = aC.espTeamColor,
    Flag = 'espTeamColor',
    Callback = function(bl)
        aC.espTeamColor = bl
    end,
}
bk:Toggle{
    Title = '休眠透视',
    Value = false,
    Flag = 'espDormant',
    Callback = function(bl)
        aC.espDormant = bl
    end,
}
bk:Slider{
    Title = '休眠时间 (秒)',
    Value = {
        Min = 1,
        Max = 15,
        Default = 4,
    },
    Flag = 'espDormantTime',
    Callback = function(bl)
        aC.espDormantTime = bl
    end,
}
bk:Slider{
    Title = '最大距离',
    Value = {
        Min = 100,
        Max = 3000,
        Default = 3000,
    },
    Step = 50,
    Flag = 'espMaxDist',
    Callback = function(bl)
        aC.espMaxDist = bl
    end,
}
bk:Section{
    Title = '透视 - 材质',
}
bk:Toggle{
    Title = '材质透视',
    Value = true,
    Flag = 'espChams',
    Callback = function(bl)
        aC.espChams = bl
    end,
}
bk:Dropdown{
    Title = '透视模式',
    Values = {
        'Glow',
        'Outline',
        'Solid',
        'Pulse',
        'Rainbow',
        'Health',
    },
    Value = 'Glow',
    Flag = 'espChamsMode',
    Callback = function(bl)
        aC.espChamsMode = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Toggle{
    Title = '仅可见',
    Value = false,
    Flag = 'espChamsOccluded',
    Callback = function(bl)
        aC.espChamsOccluded = bl
    end,
}
bk:Slider{
    Title = '填充透明度',
    Value = {
        Min = 0,
        Max = 100,
        Default = 60,
    },
    Flag = 'espFill',
    Callback = function(bl)
        aC.espFill = bl / 100
    end,
}
bk:Section{
    Title = '透视 - 方框',
}
bk:Toggle{
    Title = '方框',
    Value = false,
    Flag = 'espBox',
    Callback = function(bl)
        aC.espBox = bl
    end,
}
bk:Dropdown{
    Title = '方框样式',
    Values = {
        'Corner',
        'Full',
    },
    Value = 'Corner',
    Flag = 'espBoxStyle',
    Callback = function(bl)
        aC.espBoxStyle = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Toggle{
    Title = '方框填充',
    Value = false,
    Flag = 'espBoxFill',
    Callback = function(bl)
        aC.espBoxFill = bl
    end,
}
bk:Toggle{
    Title = '血条',
    Value = false,
    Flag = 'espHealth',
    Callback = function(bl)
        aC.espHealth = bl
    end,
}
bk:Toggle{
    Title = '血量数字',
    Value = true,
    Flag = 'espHealthText',
    Callback = function(bl)
        aC.espHealthText = bl
    end,
}
bk:Toggle{
    Title = '护甲条',
    Value = false,
    Flag = 'espArmor',
    Callback = function(bl)
        aC.espArmor = bl
    end,
}
bk:Section{
    Title = '透视 - 信息',
}
bk:Toggle{
    Title = '名称',
    Value = true,
    Flag = 'espNames',
    Callback = function(bl)
        aC.espNames = bl
    end,
}
bk:Toggle{
    Title = '武器',
    Value = false,
    Flag = 'espWeapon',
    Callback = function(bl)
        aC.espWeapon = bl
    end,
}
bk:Toggle{
    Title = '标记',
    Value = false,
    Flag = 'espFlags',
    Callback = function(bl)
        aC.espFlags = bl
    end,
}
bk:Toggle{
    Title = '距离',
    Value = true,
    Flag = 'espDistance',
    Callback = function(bl)
        aC.espDistance = bl
    end,
}
bk:Slider{
    Title = '文字大小',
    Value = {
        Min = 9,
        Max = 18,
        Default = 12,
    },
    Flag = 'espTextSize',
    Callback = function(bl)
        aC.espTextSize = bl
    end,
}
bk:Section{
    Title = '透视 - 线条',
}
bk:Toggle{
    Title = '骨骼',
    Value = false,
    Flag = 'espSkeleton',
    Callback = function(bl)
        aC.espSkeleton = bl
    end,
}
bk:Toggle{
    Title = '头部圆点',
    Value = false,
    Flag = 'espHeadDot',
    Callback = function(bl)
        aC.espHeadDot = bl
    end,
}
bk:Toggle{
    Title = '吸附线',
    Value = false,
    Flag = 'espSnap',
    Callback = function(bl)
        aC.espSnap = bl
    end,
}
bk:Dropdown{
    Title = '吸附线起点',
    Values = {
        'Bottom',
        'Center',
        'Top',
    },
    Value = 'Bottom',
    Flag = 'espSnapFrom',
    Callback = function(bl)
        aC.espSnapFrom = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Toggle{
    Title = '屏幕外箭头',
    Value = false,
    Flag = 'espArrows',
    Callback = function(bl)
        aC.espArrows = bl
    end,
}
bk:Slider{
    Title = '箭头半径',
    Value = {
        Min = 60,
        Max = 500,
        Default = 220,
    },
    Step = 10,
    Flag = 'espArrowRadius',
    Callback = function(bl)
        aC.espArrowRadius = bl
    end,
}
bk:Slider{
    Title = '箭头大小',
    Value = {
        Min = 8,
        Max = 30,
        Default = 14,
    },
    Flag = 'espArrowSize',
    Callback = function(bl)
        aC.espArrowSize = bl
    end,
}
bk:Section{
    Title = '透视 - 声音',
}

do
    local KindText = {
        shot = '枪声',
        steps = '脚步',
    }
    local bl, bm, bn, bo, bp, bq, br, bs, bt = false, Color3.fromRGB(255, 190, 60), 3, true, {}, {
        'Bomb',
        'Plant',
        'Defus',
        'Killed',
        'Music',
        'Hostage',
        'Round',
        'Win',
    }, 7, 16, RaycastParams.new()

    bt.FilterType = Enum.RaycastFilterType.Exclude

    local function q()
        local bu = {}

        for bv, bw in ipairs(aa.entities())do
            if h(bw) and bw:GetAttribute'Dead' == false then
                local bx = bw.Character

                if not (bx and bx:IsDescendantOf(workspace)) then
                    local by = bw:GetAttribute'CurrentEquipped'
                    local bz, bA = pcall(ar.JSONDecode, ar, type(by) == 'string' and by or '')

                    bu[#bu + 1] = {
                        name = bw.Name,
                        weapon = bz and (type(bA) == 'table' and bA.Name) or nil,
                    }
                end
            end
        end

        return bu
    end
    local function v(bu, bv)
        local bw = q()

        if #bw == 1 then
            return bw[1].name
        end
        if bu then
            local bx

            for by, bz in ipairs(bw)do
                if bz.weapon == bv then
                    if bx then
                        return nil
                    end

                    bx = bz.name
                end
            end

            return bx
        end

        return nil
    end
    local function K(bu)
        pcall(function()
            bu.part:Destroy()
        end)
    end
    local function N()
        local bu = Instance.new'Part'

        bu.Anchored, bu.CanCollide, bu.CanQuery, bu.CanTouch, bu.CastShadow = true, false, false, false, false
        bu.Transparency = 1
        bu.Size = Vector3.new(0.2, 0.2, 0.2)
        bu.Parent = aS

        local bv = Instance.new'BillboardGui'

        bv.Size = UDim2.fromOffset(170, 62)
        bv.AlwaysOnTop = true
        bv.Adornee = bu
        bv.Parent = bu

        local bw = Instance.new'Frame'

        bw.AnchorPoint = Vector2.new(0.5, 0)
        bw.Position = UDim2.new(0.5, 0, 0, 0)
        bw.Size = UDim2.fromOffset(14, 14)
        bw.BorderSizePixel = 0
        bw.Parent = bv;
        (Instance.new('UICorner', bw)).CornerRadius = UDim.new(1, 0)

        local bx = Instance.new('UIStroke', bw)

        bx.Thickness = 2

        local by = Instance.new'TextLabel'

        by.Position = UDim2.fromOffset(0, 22)
        by.Size = UDim2.new(1, 0, 0, 40)
        by.BackgroundTransparency = 1
        by.Font = Enum.Font.GothamBold
        by.TextSize = 12
        by.TextStrokeTransparency = 0.4
        by.TextYAlignment = Enum.TextYAlignment.Top
        by.Parent = bv

        local bz = Instance.new'BoxHandleAdornment'

        bz.Size = Vector3.new(3, 5.5, 3)
        bz.AlwaysOnTop = true
        bz.ZIndex = 5
        bz.Adornee = bu
        bz.Parent = bu

        return {
            part = bu,
            ring = bw,
            stroke = bx,
            text = by,
            box = bz,
        }
    end
    local function c(bu)
        if not bl or aa.unloaded or type(bu) ~= 'table' then
            return
        end

        local bv = bu.Position

        if typeof(bv) ~= 'Vector3' then
            return
        end

        local bw = tostring(bu.Name or '')

        for bx, by in ipairs(bq)do
            if bw:find(by, 1, true) then
                return
            end
        end

        local bx = _.Character
        local by = bx and bx:FindFirstChild'HumanoidRootPart'

        if by and (by.Position - bv).Magnitude < 16 then
            return
        end

        local bz = workspace:FindFirstChild'Characters'

        if bz then
            for bA, bB in ipairs(bz:GetChildren())do
                local bC = bB:IsA'Model' and bB:FindFirstChild'HumanoidRootPart'

                if bC and (bC.Position - bv).Magnitude < br then
                    return
                end
            end
        end

        local bA, bB, bC, bD = bw == 'Shoot', type(bu.Class) == 'string' and bu.Class or nil, nil, nil

        for bE, bF in ipairs(bp)do
            local bG = (bF.pos - bv).Magnitude

            if bG < bs and (not bD or bG < bD) then
                bC, bD = bF, bG
            end
        end

        if not bC then
            bC = N()
            bp[#bp + 1] = bC
        end

        local bE = os.clock()

        if bC.pos and (bC.last and (bA == bC.wasShot and (bE - bC.last > 0.05 and bE - bC.last < 1.5))) then
            local bF = (bv - bC.pos) / (bE - bC.last)

            bF = Vector3.new(bF.X, 0, bF.Z)
            bC.vel = bF.Magnitude < 32 and bF or nil
        else
            bC.vel = nil
        end

        bC.wasShot = bA
        bC.pos, bC.last = bv, bE
        bC.kind = bA and (bB or 'shot') or 'steps'
        bt.FilterDescendantsInstances = {
            _.Character,
            at,
            workspace:FindFirstChild'Debris',
        }

        local bF = (U()).Position

        bC.inView = workspace:Raycast(bF, (bv + Vector3.new(0, 2.5, 0)) - bF, bt) == nil
        bC.who = v(bA, bB) or bC.who
        bC.part.CFrame = CFrame.new(bv + Vector3.new(0, 1.5, 0))
    end

    local bu

    pcall(function()
        bu = a2.Sound.ReplicateSound.Connect(function(bv)
            pcall(c, bv)
        end)
    end)
    aa.onUnload(function()
        if type(bu) == 'function' then
            pcall(bu)
        end

        for bv, bw in ipairs(bp)do
            K(bw)
        end

        bp = {}
    end)
    aa.connect(O.RenderStepped, function()
        if #bp == 0 then
            return
        end

        local bv, bw = os.clock(), (U()).Position

        for bx = #bp, 1, -1 do
            local by = bp[bx]
            local bz = bv - by.last

            if not bl or bz > bn then
                K(by)
                table.remove(bp, bx)
            else
                local bA = bz / bn

                by.ring.BackgroundColor3, by.stroke.Color, by.text.TextColor3 = bm, bm, bm
                by.ring.BackgroundTransparency = 0.5 + bA * 0.5
                by.stroke.Transparency = bA
                by.text.TextTransparency = bA
                by.text.TextStrokeTransparency = 0.4 + bA * 0.6

                local bB = by.vel and by.pos + by.vel * math.min(bz, 0.6) or by.pos

                by.part.CFrame = CFrame.new(bB + Vector3.new(0, 1.5, 0))
                by.box.Visible = bo
                by.box.Color3 = bm
                by.box.Transparency = 0.7 + bA * 0.3
                by.box.CFrame = CFrame.new(0, by.wasShot and -3.25 or 1.25, 0)
                by.text.Text = (by.who and by.who .. ' ' or '') .. ((KindText[by.kind] or by.kind) .. ('  ' .. (math.floor((by.pos - bw).Magnitude * 0.28) .. ('m' .. (by.inView and ' 视野内' or '')))))
                by.ring.Size = by.inView and UDim2.fromOffset(20, 20) or UDim2.fromOffset(14, 14)
            end
        end
    end)
    bk:Toggle{
        Title = '声音透视',
        Value = false,
        Flag = 'soundEsp',
        Callback = function(bv)
            bl = bv
        end,
    }
    bk:Colorpicker{
        Title = '声音标记颜色',
        Default = bm,
        Flag = 'soundEspColor',
        Callback = function(bv)
            bm = bv
        end,
    }
    bk:Toggle{
        Title = '声音幽灵框',
        Value = true,
        Flag = 'soundEspBox',
        Callback = function(bv)
            bo = bv
        end,
    }
    bk:Slider{
        Title = '声音标记时间 (秒)',
        Value = {
            Min = 1,
            Max = 10,
            Default = 3,
        },
        Step = 0.5,
        Flag = 'soundEspLife',
        Callback = function(bv)
            bn = bv
        end,
    }
end
do
    local bl, bm, bn, bo, bp = 'rbxassetid://16658221428', false, false, {}, nil

    local function r()
        if bp and bp.Parent then
            return bp
        end

        bp = Instance.new'Folder'
        bp.Name = 'ZamlbloxNametags'

        local bq = {
            function()
                return gethui()
            end,
            function()
                return game:GetService'CoreGui'
            end,
            function()
                return _:FindFirstChildOfClass'PlayerGui'
            end,
        }

        for br, bs in ipairs(bq)do
            if pcall(function()
                bp.Parent = bs()
            end) and bp.Parent then
                break
            end
        end

        return bp
    end
    local function y()
        local bq = Instance.new'BillboardGui'

        bq.Name = 'Tag'
        bq.AlwaysOnTop = true
        bq.LightInfluence = 0
        bq.MaxDistance = math.huge
        bq.ResetOnSpawn = false
        bq.Size = UDim2.fromOffset(300, 22)
        bq.StudsOffset = Vector3.new(0, 2.6, 0)

        local br = Instance.new'Frame'

        br.AnchorPoint = Vector2.new(0.5, 0.5)
        br.Position = UDim2.fromScale(0.5, 0.5)
        br.Size = UDim2.fromScale(0, 1)
        br.AutomaticSize = Enum.AutomaticSize.X
        br.BackgroundColor3 = Color3.fromRGB(22, 22, 22)
        br.BackgroundTransparency = 0.55
        br.BorderSizePixel = 0
        br.Parent = bq

        local bs = Instance.new'UIPadding'

        bs.PaddingLeft = UDim.new(0, 6)
        bs.PaddingRight = UDim.new(0, 6)
        bs.Parent = br

        local bt = Instance.new'UIListLayout'

        bt.FillDirection = Enum.FillDirection.Horizontal
        bt.VerticalAlignment = Enum.VerticalAlignment.Center
        bt.SortOrder = Enum.SortOrder.LayoutOrder
        bt.Padding = UDim.new(0, 5)
        bt.Parent = br

        local bu = Instance.new'Frame'

        bu.LayoutOrder = 1
        bu.Size = UDim2.fromOffset(8, 8)
        bu.BorderSizePixel = 0

        local bv = Instance.new'UICorner'

        bv.CornerRadius = UDim.new(1, 0)
        bv.Parent = bu
        bu.Parent = br

        local bw = Instance.new'TextLabel'

        bw.LayoutOrder = 2
        bw.Size = UDim2.fromScale(0, 1)
        bw.AutomaticSize = Enum.AutomaticSize.X
        bw.BackgroundTransparency = 1
        bw.FontFace = Font.new(bl, Enum.FontWeight.Bold)
        bw.TextSize = 14
        bw.TextColor3 = Color3.fromRGB(222, 222, 222)
        bw.RichText = true
        bw.Parent = br

        return {
            gui = bq,
            dot = bu,
            label = bw,
        }
    end
    local function P(bq)
        local br = bo[bq]

        if br then
            pcall(function()
                br.gui:Destroy()
            end)

            bo[bq] = nil
        end
    end
    local function q()
        for bq in pairs(bo)do
            P(bq)
        end

        if bp then
            pcall(function()
                bp:Destroy()
            end)

            bp = nil
        end
    end

    aa.onUnload(q)
    aa.connect(u.PlayerRemoving, P)
    aa.connect(O.RenderStepped, function()
        if not bm then
            return
        end

        local bq, br = (U()).Position, r()

        for bs, bt in ipairs(aa.entities())do
            local bu = bt ~= _ and k(bt)
            local bv = bt ~= _ and ((not bu or aC.espTeam) and bt.Character)

            if bv and (bv:GetAttribute'Dead' and not bn) then
                bv = nil
            end
            if bv and not bv:IsDescendantOf(workspace) then
                bv = nil
            end

            local bw = bv and (bv:FindFirstChild'Head' or bv:FindFirstChild'HumanoidRootPart')

            if bw then
                local bx = bo[bt]

                if not bx or not bx.gui.Parent then
                    P(bt)

                    bx = y()
                    bo[bt] = bx
                end

                bx.dot.BackgroundColor3 = bu and aC.espTeamColor or aC.espEnemyColor

                if bx.gui.Adornee ~= bw then
                    bx.gui.Adornee = bw
                end
                if bx.gui.Parent ~= br then
                    bx.gui.Parent = br
                end

                local by = math.floor((bw.Position - bq).Magnitude * 0.28 + 0.5)
                local bz = bt.Name .. (' <font color="#E04B4B">[' .. (by .. 'm]</font>'))

                if bx.text ~= bz then
                    bx.text = bz
                    bx.label.Text = bz
                end
            else
                P(bt)
            end
        end

        local bs = aa.entities()

        for bt in pairs(bo)do
            if not table.find(bs, bt) then
                P(bt)
            end
        end
    end)
    ak.register('Nametags', tagToggle, {
        kind = 'toggle',
        title = '名称标签',
        isActive = function()
            return bm
        end,
        setState = function(bq)
            bm = bq

            if not bq then
                q()
            end

            pcall(function()
                tagToggle:Set(bq)
            end)
        end,
    })
end

bk:Section{
    Title = '第三人称',
}

do
    local bl, bm, bn, bo, bp, bq, br, bs, bt, bu, bv, bw = 'ZamlbloxThirdPerson', false, 8, 0.5, 0, true, false, 'Camera', setmetatable({}, {
        __mode = 'k',
    }), setmetatable({}, {
        __mode = 'k',
    }), false, RaycastParams.new()

    bw.FilterType = Enum.RaycastFilterType.Exclude

    local bx

    local function Q(by, bz)
        for bA, bB in ipairs(by:GetDescendants())do
            if bB:IsA'BasePart' and (bB.Name ~= 'HumanoidRootPart' and bB.Name ~= 'CameraPart') then
                bB.LocalTransparencyModifier = bz
            end
        end
    end
    local function b()
        for by, bz in pairs(bt)do
            if by.Parent then
                by.C0 = bz
            end
        end

        table.clear(bt)
    end
    local function a()
        for by in pairs(bu)do
            if by.Parent then
                by.LocalTransparencyModifier = 0
            end
        end

        table.clear(bu)
    end

    local by, bz, bA, bB = require(L.Controllers.Observers.Players.Components.CreateWeaponModel), false

    local function G(bC)
        task.spawn(function()
            if setthreadidentity then
                pcall(setthreadidentity, 2)
            end

            pcall(bC)
        end)
    end
    local function J()
        if not bz then
            return
        end

        bz, bA, bB = false, nil, nil

        local bC = au.getCurrentCharacter()

        G(function()
            by.ClearPlayerCache(_)

            if bC then
                bC.CharacterAnimator:setWeapon(nil, nil, true)
            end
        end)
    end
    local function S()
        local bC, bD = _:GetAttribute'CurrentEquipped', au.getCurrentCharacter()

        if bz and (bC == bA and bD == bB) then
            return
        end

        bA, bB, bz = bC, bD, true

        local bE, bF = pcall(ar.JSONDecode, ar, type(bC) == 'string' and bC or '')

        G(function()
            if bE and (type(bF) == 'table' and type(bF.Name) == 'string') then
                by(_, bF, {})

                if bD then
                    bD.CharacterAnimator:setWeapon(bF.Name, bF.Identifier, true)
                end
            else
                by.ClearPlayerCache(_)

                if bD then
                    bD.CharacterAnimator:setWeapon(nil, nil, true)
                end
            end
        end)
    end

    local bC

    local function H()
        if not bv then
            return
        end

        bv = false
        aH.active, aH.eye = false, nil

        b()
        a()
        J()

        if _.Character then
            bC(_.Character)
        end

        local bD = _.Character

        if bD then
            Q(bD, 1)
        end
    end
    local function i(bD)
        return math.atan2(-bD.X, -bD.Z)
    end

    local bD, bE, bF = require(L.Components.Common.CharacterPose), setmetatable({}, {
        __mode = 'k',
    }), setmetatable({}, {
        __mode = 'k',
    })

    local function W(bG)
        local bH = bE[bG]

        if not bH then
            local bI, bJ = pcall(bD.getJoints, bG)

            if bI and type(bJ) == 'table' then
                bH = bJ
                bE[bG] = bH
            end
        end

        return bH
    end

    bC = function(bG)
        if not bF[bG] then
            return
        end

        bF[bG] = nil

        local bH = W(bG)

        if bH then
            pcall(bD.applyVerticalLook, bH, 0, 0.003)
        end
    end

    local function X(bG, bH)
        local bI = aC.aa and aH.sentYaw ~= nil

        if not br and not bI then
            bC(bG)

            return
        end

        local bJ = bG:FindFirstChild'HumanoidRootPart'

        if not bJ then
            return
        end

        local bK, bL = i(bH.LookVector), bH.LookVector.Y

        if bI or bs == 'Sent Angles' and aH.sentYaw then
            bK, bL = aH.sentYaw, aH.sentPitch or bL
        end

        pcall(function()
            bJ.CFrame = bD.composeRootCFrame(bJ.Position, bK)
        end)

        local bM = W(bG)

        if bM then
            pcall(bD.applyVerticalLook, bM, math.clamp(bL, -1, 1), 0.003)

            bF[bG] = true
        end
    end
    local function U()
        local bG = _.Character

        if not bm or not bG or bG:GetAttribute'Dead' then
            H()

            return
        end

        local bH = at.CFrame

        aH.eye, aH.active = bH, true
        bv = true

        local bI, bJ = bH.Position, bH:VectorToWorldSpace(Vector3.new(bp, bo, bn))
        local bK = bJ.Magnitude

        if bK > 0.01 then
            if bq then
                bw.FilterDescendantsInstances = {bG, at}

                local bL = workspace:Raycast(bI, bJ, bw)

                if bL then
                    bK = math.max((bL.Position - bI).Magnitude - 0.3, 0.2)
                end
            end

            at.CFrame = bH.Rotation + (bI + bJ.Unit * bK)
            bx = at.CFrame
        end

        Q(bG, 0)

        local bL = p()
        local bM = bL and (bL.Viewmodel and bL.Viewmodel.Model)

        if bM then
            for bN, bO in ipairs(bM:GetDescendants())do
                if bO:IsA'BasePart' then
                    bO.LocalTransparencyModifier = 1
                    bu[bO] = true
                end
            end
        end

        X(bG, bH)
        S()
    end

    O:BindToRenderStep(bl, Enum.RenderPriority.Last.Value, U)
    aa.connect(O.Heartbeat, function()
        if bx and (aH.active and (aH.eye and at.CFrame == bx)) then
            at.CFrame = aH.eye
        end

        bx = nil
    end)
    aa.onUnload(function()
        pcall(function()
            O:UnbindFromRenderStep(bl)
        end)
        H()
    end)

    local bG = bk:Toggle{
        Title = '第三人称',
        Value = false,
        Flag = 'thirdPerson',
        Callback = function(bG)
            bm = bG
        end,
    }

    ak.register('Third Person', bG, {
        kind = 'toggle',
        title = '第三人称',
        isActive = function()
            return bm
        end,
        setState = function(bH)
            bm = bH

            pcall(function()
                bG:Set(bH)
            end)
        end,
    })
    bk:Slider{
        Title = '距离',
        Value = {
            Min = 2,
            Max = 25,
            Default = 8,
        },
        Step = 0.5,
        Flag = 'tpDistance',
        Callback = function(bH)
            bn = bH
        end,
    }
    bk:Slider{
        Title = '高度',
        Value = {
            Min = -2,
            Max = 5,
            Default = 0.5,
        },
        Step = 0.25,
        Flag = 'tpHeight',
        Callback = function(bH)
            bo = bH
        end,
    }
    bk:Slider{
        Title = '肩部偏移',
        Value = {
            Min = -4,
            Max = 4,
            Default = 0,
        },
        Step = 0.25,
        Flag = 'tpShoulder',
        Callback = function(bH)
            bp = bH
        end,
    }
    bk:Toggle{
        Title = '相机碰撞',
        Value = true,
        Flag = 'tpCollide',
        Callback = function(bH)
            bq = bH
        end,
    }
    bk:Toggle{
        Title = '身体旋转',
        Value = false,
        Flag = 'tpHeadRot',
        Callback = function(bH)
            br = bH
        end,
    }
    bk:Dropdown{
        Title = '身体朝向跟随',
        Values = {
            'Camera',
            'Sent Angles',
        },
        Value = 'Camera',
        Flag = 'tpHeadFollow',
        Callback = function(bH)
            bs = type(bH) == 'table' and bH[1] or bH
        end,
    }
end
do
    local bl, bm, bn, bo = game:GetService'CollectionService', require(L.Shared.GrenadeSimulator), require(L.Database.Security.Remotes), L.Components.Common.VFXLibary
    local bp, bq, br, bs, bt, bu, bv, bw, bx, by, bz, bA = require(bo.FlashEffect), require(bo.CreateVoxelSmoke), workspace:FindFirstChild'Debris', 0.016666666666667, 300, 20, 0.7, {
        ['HE Grenade'] = {
            color = Color3.fromRGB(255, 60, 60),
            radius = 26,
            linger = 0.6,
        },
        Flashbang = {
            color = Color3.fromRGB(255, 255, 190),
            radius = 20,
            linger = 0.6,
        },
        ['Smoke Grenade'] = {
            color = Color3.fromRGB(170, 170, 170),
            radius = 11,
            linger = 18,
        },
        Molotov = {
            color = Color3.fromRGB(255, 140, 40),
            radius = 11,
            linger = 7,
        },
        ['Incendiary Grenade'] = {
            color = Color3.fromRGB(255, 140, 40),
            radius = 11,
            linger = 7,
        },
        ['Decoy Grenade'] = {
            color = Color3.fromRGB(80, 200, 120),
            radius = 4,
            linger = 15,
        },
    }, {
        Molotov = true,
        ['Incendiary Grenade'] = true,
    }, {}, {
        Radius = 0.25,
        Restitution = 0.4,
        MaxBounces = 20,
        FuseTime = 0,
    }, {
        ['HE Grenade'] = 1.6,
        Flashbang = 1.6,
        Molotov = 2,
        ['Incendiary Grenade'] = 2,
    }

    pcall(function()
        bn.Projectile.Spawn.Listen(function(bB)
            if type(bB) == 'table' and (type(bB.Weapon) == 'string' and type(bB.Physics) == 'table') then
                by[bB.Weapon] = bB.Physics
            end
        end)
    end)

    local bB, bC, bD, bE = false, false, false, Instance.new'Folder'

    bE.Name = 'ZamlbloxGrenades'
    bE.Parent = at

    aa.onUnload(function()
        bE:Destroy()
    end)

    local function S(bF)
        local bG = Instance.new'Part'

        bG.Anchored, bG.CanCollide, bG.CanQuery, bG.CanTouch, bG.CastShadow = true, false, false, false, false
        bG.Material = Enum.Material.Neon
        bG.Shape = bF or Enum.PartType.Block
        bG.Transparency = bv
        bG.Parent = bE

        return bG
    end

    local bF, bG, bH = {}, 0, S(Enum.PartType.Ball)

    bH.Transparency = 1

    local function s()
        for bI = 1, #bF, 1 do
            bF[bI].Transparency = 1
        end

        bH.Transparency = 1
    end
    local function g(bI, bJ, bK, bL)
        local bM = bF[bI]

        if not bM then
            bM = S()
            bF[bI] = bM
        end

        local bN = (bK - bJ).Magnitude

        bM.Size = Vector3.new(0.08, 0.08, math.max(bN, 0.01))
        bM.CFrame = CFrame.lookAt(bJ, bK) * CFrame.new(0, 0, -bN / 2)
        bM.Color = bL
        bM.Transparency = 0.2
    end
    local function f()
        local bI = au.getCurrentCharacter()
        local bJ = bI and bI.GlobalVelocity

        return typeof(bJ) == 'Vector3' and bJ or Vector3.zero
    end
    local function W(bI, bJ)
        local bK = by[bI] or bz
        local bL = (bK.FuseTime and bK.FuseTime > 0) and bK.FuseTime or bA[bI]
        local bM, bN = {
            rangeScale = 1,
            isNearThrow = bJ == 'Near',
            radius = bK.Radius or bz.Radius,
            restitution = bK.Restitution or bz.Restitution,
            maxBounces = bK.MaxBounces or bz.MaxBounces,
            fuseTime = bL,
            minimumFuseTime = bx[bI] and 0.1 or nil,
            explodeOnFloorImpact = bx[bI] or nil,
        }, RaycastParams.new()

        bN.FilterType = Enum.RaycastFilterType.Exclude
        bN.FilterDescendantsInstances = {
            _.Character,
            at,
            br,
        }
        bN.RespectCanCollide = false
        bN.IgnoreWater = true

        if bK.CollisionGroup then
            bN.CollisionGroup = bK.CollisionGroup
        end

        local bO = U()
        local bP, bQ = bm.calculateThrowParameters(bO.Position, bO.LookVector, bJ, 1)
        local bR = bm.createInitialState(bP, bQ, bJ, f(), 1, tick())
        local bS = {
            bR.position,
        }

        for bU = 1, bt, 1 do
            local bV = bm.simulate(bR, bM, bN, bs)

            bR = bV.state
            bS[#bS + 1] = bR.position

            local bW = bR.isAtRest

            for bX, bY in ipairs(bV.events or {})do
                if bY.type == 'rest' or bY.type == 'fuse' or bY.type == 'floor_impact' then
                    bW = true
                end
            end

            if bW then
                break
            end
        end

        return bS
    end
    local function X()
        local bI = p()
        local bJ = bI and bI.Name

        if bJ and bw[bJ] then
            return bJ
        end

        return nil
    end

    local bI = 0

    aa.connect(O.RenderStepped, function()
        if not bB then
            if bG > 0 then
                s()

                bG = 0
            end

            return
        end

        local bJ = X()

        if not bJ then
            if bG > 0 then
                s()

                bG = 0
            end

            return
        end
        if os.clock() - bI < 1 / bu then
            return
        end

        bI = os.clock()

        local bK = an:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) and 'Near' or 'Far'
        local bL, bM = pcall(W, bJ, bK)

        if not bL or #bM < 2 then
            return
        end

        local bN, bO = bw[bJ], 0

        for bP = 1, #bM - 1, 2 do
            bO = bO + 1

            g(bO, bM[bP], bM[math.min(bP + 2, #bM)], bN.color)
        end
        for bP = bO + 1, #bF, 1 do
            bF[bP].Transparency = 1
        end

        bG = bO

        local bP = bN.radius

        bH.Size = Vector3.new(bP * 2, bP * 2, bP * 2)
        bH.CFrame = CFrame.new(bM[#bM])
        bH.Color = bN.color
        bH.Transparency = bv
    end)

    local bJ = {}

    aa.connect(O.Heartbeat, function()
        local bK = os.clock()

        if bC then
            for bL, bM in ipairs(bl:GetTagged'Grenade')do
                local bN = bM:GetAttribute'GrenadeName'
                local bO = bN and bw[bN]

                if bO and bM.PrimaryPart then
                    local bP = bJ[bM]

                    if not bP then
                        bP = {
                            name = bN,
                            part = S(Enum.PartType.Ball),
                        }
                        bP.part.Color = bO.color
                        bP.part.Size = Vector3.new(bO.radius * 2, bO.radius * 2, bO.radius * 2)
                        bJ[bM] = bP
                    end
                    if not bP.landedAt then
                        bP.pos = bM.PrimaryPart.Position

                        if bM:GetAttribute'SimulationFinished' then
                            bP.landedAt = bK
                        end
                    end
                end
            end
        end

        for bL, bM in pairs(bJ)do
            local bN = bw[bM.name]
            local bO, bP = bM.landedAt and bK - bM.landedAt > bN.linger, not bL.Parent and not bM.landedAt

            if not bC or bO or bP then
                bM.part:Destroy()

                bJ[bL] = nil
            else
                bM.part.CFrame = CFrame.new(bM.pos)
                bM.part.Transparency = bv
            end
        end
    end)

    do
        local bK

        bK = Q(bp.Flash, function(...)
            if not aa.unloaded and aC.antiFlash then
                return false
            end

            return bK(...)
        end)
        aC.cancelFlash = function()
            pcall(function()
                if bp.IsFlashed() then
                    bp.CancelFlash()
                end
            end)
        end

        local bL

        bL = Q(bq.Create, function(...)
            if not aa.unloaded and bD then
                return nil
            end

            return bL(...)
        end)
    end

    if setthreadidentity then
        pcall(setthreadidentity, 8)
    end

    ak.register('Grenade Trajectory', previewToggle, {
        kind = 'toggle',
        title = '手雷轨迹',
        isActive = function()
            return bB
        end,
        setState = function(bK)
            bB = bK

            pcall(function()
                previewToggle:Set(bK)
            end)
        end,
    })

    local bK = {
        {
            '高爆半径',
            'HE Grenade',
            26,
        },
        {
            '闪光半径',
            'Flashbang',
            20,
        },
        {
            '烟雾半径',
            'Smoke Grenade',
            11,
        },
        {
            '燃烧半径',
            'Molotov',
            11,
        },
    }

    for bL, bM in ipairs(bK)do
        bk:Slider{
            Title = bM[1],
            Value = {
                Min = 2,
                Max = 40,
                Default = bM[3],
            },
            Flag = 'grenadeRadius_' .. bM[2],
            Callback = function(bN)
                bw[bM[2] ].radius = bN

                if bM[2] == 'Molotov' then
                    bw['Incendiary Grenade'].radius = bN
                end

                for bO, bP in pairs(bJ)do
                    local bQ = bw[bP.name].radius

                    bP.part.Size = Vector3.new(bQ * 2, bQ * 2, bQ * 2)
                end
            end,
        }
    end
end

bk:Section{
    Title = '相机',
}

do
    local bl, bm, bn, bo = 'ZamlbloxCameraMods', false, 90
    local bp, bq, br = false, 70
    local bs, bt, bu, bv, bw, bx = false, 0, 0, 0, false, nil

    local function a()
        if bx and bx.Parent then
            return bx
        end

        local by = _:FindFirstChildOfClass'PlayerGui'

        bx = by and by:FindFirstChild('SniperScope', true)

        return bx
    end
    local function T()
        local by = a()

        if by and by.Visible then
            return true
        end

        local bz = p()

        return bz ~= nil and (bz.IsAiming == true or bz.IsSniperScoped == true or (bz.CurrentScopeIncrement or 0) > 0)
    end

    do
        local by, bz = require(L.Classes.WeaponComponent.Classes.Viewmodel), nil

        bz = Q(by.render, function(bA, ...)
            local bB = bz(bA, ...)

            if bA.Player == _ then
                aC.vmModel = bA.Model
            end
            if not aa.unloaded and (bs and (not aH.active and (bA.Player == _ and bA.Model))) then
                pcall(function()
                    bA.Model:PivotTo(bA.Model:GetPivot() * CFrame.new(bt, bu, bv))

                    if bA.LargeWeaponModel and bA.SmallWeaponModel then
                        bA.LargeWeaponModel:PivotTo(bA.SmallWeaponModel:GetPivot())
                    end
                end)
            end

            return bB
        end)
    end

    local by = {}

    for bz = 1, 4, 1 do
        local bA = Instance.new'Frame'

        bA.BorderSizePixel = 0
        bA.Visible = false
        bA.Parent = aL

        local bB = Instance.new'UIGradient'

        bB.Rotation = bz <= 2 and 0 or 90
        bB.Parent = bA
        by[bz] = bA
    end

    local bz, bA, bB = NumberSequence.new(0), NumberSequence.new(1, 0), NumberSequence.new(0, 1)

    local function n()
        local bC = aC.scopeStyle == 'Gradient'
        local bD, bE, bF, bG = bC and aC.scopeGap or 0, bC and aC.scopeLen / 100 or 1, bC and aC.scopeThick or 1, bC and aC.scopeColor or Color3.new(0, 0, 0)

        for bH, bI in ipairs(by)do
            local bJ = bI:FindFirstChildOfClass'UIGradient'

            bI.BackgroundColor3 = bG

            if bH == 1 then
                bI.AnchorPoint = Vector2.new(1, 0.5)
                bI.Position = UDim2.new(0.5, -bD, 0.5, 0)
                bI.Size = UDim2.new(0.5 * bE, 0, 0, bF)
                bJ.Transparency = bC and bA or bz
            elseif bH == 2 then
                bI.AnchorPoint = Vector2.new(0, 0.5)
                bI.Position = UDim2.new(0.5, bD, 0.5, 0)
                bI.Size = UDim2.new(0.5 * bE, 0, 0, bF)
                bJ.Transparency = bC and bB or bz
            elseif bH == 3 then
                bI.AnchorPoint = Vector2.new(0.5, 1)
                bI.Position = UDim2.new(0.5, 0, 0.5, -bD)
                bI.Size = UDim2.new(0, bF, 0.5 * bE, 0)
                bJ.Transparency = bC and bA or bz
            else
                bI.AnchorPoint = Vector2.new(0.5, 0)
                bI.Position = UDim2.new(0.5, 0, 0.5, bD)
                bI.Size = UDim2.new(0, bF, 0.5 * bE, 0)
                bJ.Transparency = bC and bB or bz
            end
        end
    end

    n()

    local bC = {}

    local function J(bD)
        for bE, bF in ipairs(bD:GetDescendants())do
            -- 原来只认名为 Left/Right/Top/Bottom 的 Frame 和 ImageLabel，
            -- 换成遮整个 GUI 的所有可视元素，避免漏掉 ImageButton / 其它命名 / 自定义边框
            local bG = bF:IsA'GuiObject'

            if bG then
                if bC[bF] == nil then
                    bC[bF] = {
                        'Visible',
                        bF.Visible,
                    }
                end

                bF.Visible = false
            end
        end
    end
    local function S()
        for bD, bE in pairs(bC)do
            if bD.Parent then
                pcall(function()
                    bD[bE[1] ] = bE[2]
                end)
            end
        end

        table.clear(bC)
    end

    O:BindToRenderStep(bl, Enum.RenderPriority.Last.Value + 1, function()
        local bD, bE = T(), at.FieldOfView

        pcall(function()
            if _G.ZB and _G.ZB.scopeOverlay and _G.ScopeEffect then
                -- 只对狙击镜生效：T() 对任意武器 ADS 都返回 true，
                -- 直接用它会让普通开镜也盖上一层全屏黑圈
                local _zbSniper = false
                local _zbGui = a()
                if _zbGui and _zbGui.Visible then
                    _zbSniper = true
                else
                    local _zbW = p()
                    _zbSniper = (_zbW ~= nil and _zbW.IsSniperScoped == true)
                end
                _G.ScopeEffect.SetScoped(bD and _zbSniper)
            end
        end)
        local bF = bE < bn - 0.5 and (bo ~= nil and bE < bo - 0.5)

        if not bD and not bF then
            if bm then
                at.FieldOfView = bn
            else
                bq = bE
            end

            br = an.MouseDeltaSensitivity
        elseif bp then
            at.FieldOfView = bm and bn or bq

            if br then
                an.MouseDeltaSensitivity = br
            end
        end

        local bG = a()
        -- 不再依赖 .Visible：开镜渐隐阶段边框提前恢复正常，会造成黑边一闪
        local bH = bw and (bG ~= nil)

        if bH then
            J(bG)
        elseif next(bC) then
            S()
        end

        for bI, bJ in ipairs(by)do
            bJ.Visible = bH
        end
    end)
    aa.onUnload(function()
        pcall(function()
            O:UnbindFromRenderStep(bl)
        end)
        S()

        if bo then
            at.FieldOfView = bo
        end
    end)

    local bD = bk:Toggle{
        Title = '视场修改器',
        Value = false,
        Flag = 'fovChanger',
        Callback = function(bD)
            if bD and not bm then
                bo = at.FieldOfView
            end

            bm = bD

            if not bD and (bo and not T()) then
                at.FieldOfView = bo
            end
        end,
    }

    ak.register('FOV Changer', bD, {
        kind = 'toggle',
        title = '视场修改器',
        isActive = function()
            return bm
        end,
        setState = function(bE)
            if bE and not bm then
                bo = at.FieldOfView
            end

            bm = bE

            if not bE and (bo and not T()) then
                at.FieldOfView = bo
            end

            pcall(function()
                bD:Set(bE)
            end)
        end,
    })
    bk:Slider{
        Title = '视场大小',
        Value = {
            Min = 50,
            Max = 120,
            Default = 90,
        },
        Flag = 'fovSlider',
        Callback = function(bE)
            bn = bE
        end,
    }
    bk:Toggle{
        Title = '无开镜缩放',
        Value = false,
        Flag = 'noScopeZoom',
        Callback = function(bE)
            bp = bE
        end,
    }
    bk:Toggle{
        Title = '无开镜边框',
        Value = false,
        Flag = 'noScopeBorders',
        Callback = function(bE)
            bw = bE
        end,
    }
    bk:Dropdown{
        Title = '开镜准线',
        Values = {
            'Line',
            'Gradient',
        },
        Value = 'Line',
        Flag = 'scopeStyle',
        Callback = function(bE)
            aC.scopeStyle = type(bE) == 'table' and bE[1] or bE

            n()
        end,
    }
    bk:Colorpicker{
        Title = '准线颜色',
        Default = aC.scopeColor,
        Flag = 'scopeColor',
        Callback = function(bE)
            aC.scopeColor = bE

            n()
        end,
    }
    bk:Slider{
        Title = '准线长度',
        Value = {
            Min = 10,
            Max = 100,
            Default = 60,
        },
        Step = 5,
        Flag = 'scopeLen',
        Callback = function(bE)
            aC.scopeLen = bE

            n()
        end,
    }
    bk:Slider{
        Title = '准线间隙',
        Value = {
            Min = 0,
            Max = 80,
            Default = 12,
        },
        Flag = 'scopeGap',
        Callback = function(bE)
            aC.scopeGap = bE

            n()
        end,
    }
    bk:Slider{
        Title = '准线粗细',
        Value = {
            Min = 1,
            Max = 5,
            Default = 1,
        },
        Flag = 'scopeThick',
        Callback = function(bE)
            aC.scopeThick = bE

            n()
        end,
    }

    do
        local bE = false

        pcall(function()
            local bF = require(L.Controllers.CameraController)

            for bG, bH in ipairs{
                'weaponKick',
                'BombExploded',
                'OnLanded',
            }do
                local bI = bF[bH]

                if type(bI) == 'function' then
                    bF[bH] = function(...)
                        if bE and not aa.unloaded then
                            return
                        end

                        return bI(...)
                    end

                    aa.onUnload(function()
                        bF[bH] = bI
                    end)
                end
            end
        end)
        bk:Toggle{
            Title = '移除屏幕抖动',
            Value = false,
            Flag = 'noShake',
            Callback = function(bF)
                bE = bF
            end,
        }
    end

    bk:Toggle{
        Title = '防闪光',
        Value = false,
        Flag = 'antiFlash',
        Callback = function(bE)
            aC.antiFlash = bE

            if bE and aC.cancelFlash then
                aC.cancelFlash()
            end
        end,
    }
    bk:Toggle{
        Title = '视图模型修改器',
        Value = false,
        Flag = 'vmChanger',
        Callback = function(bE)
            bs = bE
        end,
    }

    for bE, bF in ipairs{
        {
            'x',
            'vmX',
        },
        {
            'y',
            'vmY',
        },
        {
            'z',
            'vmZ',
        },
    }do
        bk:Slider{
            Title = '视图模型 ' .. bF[1]:upper(),
            Value = {
                Min = -3,
                Max = 3,
                Default = 0,
            },
            Step = 0.05,
            Flag = bF[2] .. 'Slider',
            Callback = function(bG)
                if bF[1] == 'x' then
                    bt = bG
                elseif bF[1] == 'y' then
                    bu = bG
                else
                    bv = bG
                end
            end,
        }
    end
end

bk:Section{
    Title = '视图模型透视',
}

do
    local bl, bm, bn, bo, bp, bq, br, bs = false, 'ForceField', Color3.fromRGB(120, 170, 255), 0, {
        ForceField = Enum.Material.ForceField,
        Neon = Enum.Material.Neon,
        Glass = Enum.Material.Glass,
        Flat = Enum.Material.SmoothPlastic,
    }, {}, false, 0

    local function y()
        for bt, bu in pairs(bq)do
            pcall(function()
                bt.Material, bt.Color, bt.Transparency = bu.mat, bu.color, bu.transp

                if bu.tex then
                    bt.TextureID = bu.tex
                end

                for bv, bw in ipairs(bu.sa)do
                    bw.Parent = bt
                end
            end)
        end

        bq = {}
    end

    aa.onUnload(y)

    local function P(bt, bu)
        for bv, bw in ipairs(bt:GetDescendants())do
            if bw:IsA'BasePart' then
                local bx = bq[bw]

                if not bx and bw.Transparency < 1 then
                    bx = {
                        mat = bw.Material,
                        color = bw.Color,
                        transp = bw.Transparency,
                        sa = {},
                    }

                    if bw:IsA'MeshPart' then
                        bx.tex = bw.TextureID
                    end

                    for by, bz in ipairs(bw:GetChildren())do
                        if bz:IsA'SurfaceAppearance' then
                            bx.sa[#bx.sa + 1] = bz
                        end
                    end

                    bq[bw] = bx
                    bx.fresh = true
                end
                if bx and (bu or bx.fresh) then
                    bx.fresh = nil

                    pcall(function()
                        for by, bz in ipairs(bx.sa)do
                            bz.Parent = nil
                        end

                        if bx.tex then
                            bw.TextureID = ''
                        end

                        bw.Material = bp[bm] or Enum.Material.ForceField
                        bw.Color = bn
                        bw.Transparency = math.max(bx.transp, bo)
                    end)
                end
            end
        end
    end

    aa.connect(O.RenderStepped, function()
        if not bl then
            return
        end

        local bt = os.clock()

        if not br and bt - bs < 0.2 then
            return
        end

        bs = bt

        local bu = aC.vmModel

        if bu and bu.Parent then
            P(bu, br)

            br = false
        end
    end)
    bk:Toggle{
        Title = '视图模型透视',
        Value = false,
        Flag = 'vmChams',
        Callback = function(bt)
            bl = bt

            if bt then
                br = true
            else
                y()
            end
        end,
    }
    bk:Dropdown{
        Title = '透视材质',
        Values = {
            'ForceField',
            'Neon',
            'Glass',
            'Flat',
        },
        Value = 'ForceField',
        Flag = 'vmChamsMaterial',
        Callback = function(bt)
            bm = type(bt) == 'table' and bt[1] or bt
            br = true
        end,
    }
    bk:Colorpicker{
        Title = '透视颜色',
        Default = bn,
        Flag = 'vmChamsColor',
        Callback = function(bt)
            bn = bt
            br = true
        end,
    }
    bk:Slider{
        Title = '透视透明度',
        Value = {
            Min = 0,
            Max = 95,
            Default = 0,
        },
        Step = 5,
        Flag = 'vmChamsTransp',
        Callback = function(bt)
            bo = bt / 100
            br = true
        end,
    }
end

bk:Section{
    Title = '角色模型更换',
}

do
    local bl, bm, bn, bo, bp, bq = {
        on = false,
        target = 'Self',
        source = 'Anarchist',
        user = '',
        avatar = nil,
        avatarFor = nil,
        gen = 0,
        file = nil,
        assetId = '',
        custom = nil,
        customFor = nil,
        hat = '无',
        hatScale = 1.5,
    }, 'zaml/characters', {
        Torso = {
            'UpperTorso',
            CFrame.new(0, -0.2, 0),
        },
        ['Left Arm'] = {
            'LeftUpperArm',
            CFrame.new(0, -0.45, 0),
        },
        ['Right Arm'] = {
            'RightUpperArm',
            CFrame.new(0, -0.45, 0),
        },
        ['Left Leg'] = {
            'LeftUpperLeg',
            CFrame.new(0, -0.6, 0),
        },
        ['Right Leg'] = {
            'RightUpperLeg',
            CFrame.new(0, -0.6, 0),
        },
    }, {}, {
        Head = true,
        UpperTorso = true,
        LowerTorso = true,
        LeftUpperArm = true,
        LeftLowerArm = true,
        LeftHand = true,
        RightUpperArm = true,
        RightLowerArm = true,
        RightHand = true,
        LeftUpperLeg = true,
        LeftLowerLeg = true,
        LeftFoot = true,
        RightUpperLeg = true,
        RightLowerLeg = true,
        RightFoot = true,
    }, {}

    local PRESET = {
        ['Tung Tung Sahur'] = '137189209569355',
         ['大卫'] = '11815461200',
          ['女孩1'] = '135128682063660',
            ['我们之中'] = '6892455235',
             ['C00LKIDD（赞助者）'] = '79032201731225',
    }

    -- 头顶帽子：在替换模型的 Head 上加一顶帽子（填 Roblox 帽子资产 ID）
    local HAT = {
        ['圣诞帽'] = '15780789636',
        ['高顶帽'] = '11870310728',
    }
    local function isIdSource(bs)
        return bs == 'Custom Model' or PRESET[bs] ~= nil
    end

    local function q()
        return bl.source == 'IDF' or bl.source == 'Anarchist'
    end
    local function v()
        if bl.source == 'Roblox Avatar' then
            return bl.avatar
        end
        if isIdSource(bl.source) then
            return bl.custom
        end

        local br = L:FindFirstChild'Assets' and L.Assets:FindFirstChild'Characters'

        return br and br:FindFirstChild(bl.source)
    end
    local function K()
        if bl.source == 'Roblox Avatar' then
            return 'avatar:' .. tostring(bl.avatarFor)
        end
        if isIdSource(bl.source) then
            return 'custom:' .. tostring(bl.customFor)
        end

        return bl.source
    end
    local function N(br)
        local bs = bo[br]

        if not bs then
            return
        end

        bo[br] = nil

        pcall(function()
            bs.overlay:Destroy()
        end)

        for bt, bu in pairs(bs.hidden)do
            pcall(function()
                bt.Transparency = bu.t

                if bu.m ~= nil then
                    bt.LocalTransparencyModifier = bu.m
                end
            end)
        end
    end
    local function c()
        for br in pairs(bo)do
            N(br)
        end
    end

    local hatElement, hatScaleElement
    local hatCache, hatWarned = {}, {}

    local function hatSourceId()
        local choice = hatElement and hatElement.Value or bl.hat

        if type(choice) == 'table' then
            choice = choice[1]
        end

        return HAT[choice] or ''
    end

    local function hatScale()
        local value = hatScaleElement and hatScaleElement.Value

        if type(value) == 'table' then
            value = value.Default
        end

        return math.clamp(tonumber(value or bl.hatScale) or 1.5, 0.5, 3)
    end

    local function loadHat(id)
        id = tostring(id or ''):match'%d+'

        if not id then
            return nil
        end
        if hatCache[id] then
            return hatCache[id]
        end

        local ok, objects = pcall(function()
            return game:GetObjects('rbxassetid://' .. id)
        end)
        local source = ok and type(objects) == 'table' and objects[1]

        if not source then
            local loaded, result = pcall(function()
                return game:GetService'InsertService':LoadAsset(tonumber(id))
            end)

            source = loaded and result
        end

        local handle

        if source and source:IsA'BasePart' then
            handle = source
        elseif source and source:IsA'Accessory' then
            handle = source:FindFirstChild'Handle'
        end
        if source and not handle then
            local accessory = source:FindFirstChildWhichIsA('Accessory', true)

            handle = accessory and accessory:FindFirstChild'Handle'
        end
        if source and not handle then
            local named = source:FindFirstChild('Handle', true)

            handle = named and named:IsA'BasePart' and named or nil
        end
        if source and not handle then
            handle = source:FindFirstChildWhichIsA('BasePart', true)
        end

        local template = handle and handle:Clone()

        if source then
            pcall(function()
                source:Destroy()
            end)
        end
        if not template then
            return nil
        end

        for hatIndex, descendant in ipairs(template:GetDescendants()) do
            if descendant:IsA'JointInstance' or descendant:IsA'WeldConstraint'
                or descendant:IsA'LuaSourceContainer' or descendant:IsA'Humanoid'
                or descendant:IsA'Animator' or descendant:IsA'AnimationController' then
                pcall(function()
                    descendant:Destroy()
                end)
            end
        end

        template.Name = 'ZbHatHandle'
        template.Anchored = false
        template.CanCollide, template.CanQuery, template.CanTouch = false, false, false
        template.Massless, template.CastShadow = true, false
        template.Transparency, template.LocalTransparencyModifier = 0, 0

        hatCache[id] = template

        return template
    end

    local function hatHead(overlay)
        local direct = overlay:FindFirstChild'Head'

        if direct and direct:IsA'BasePart' then
            return direct
        end

        local fuzzy, top, topY

        for hatIndex, part in ipairs(overlay:GetDescendants()) do
            if part:IsA'BasePart' then
                local name = part.Name:lower()

                if name == 'head' then
                    return part
                end
                if not fuzzy and (name:find'head' or name:find'头') then
                    fuzzy = part
                end

                local y = part.Position.Y + part.Size.Y * 0.5

                if not topY or y > topY then
                    top, topY = part, y
                end
            end
        end

        return fuzzy or top
    end

    local function hatOffset(head, handle)
        local headAtt = head:FindFirstChild'HatAttachment' or head:FindFirstChild'HairAttachment'
        local hatAtt = handle:FindFirstChild'HatAttachment' or handle:FindFirstChild'HairAttachment'

        if headAtt and hatAtt then
            return headAtt.CFrame * hatAtt.CFrame:Inverse()
        end

        local visual = handle.Size
        local mesh = handle:FindFirstChildWhichIsA('SpecialMesh')

        if mesh and not handle:IsA'MeshPart' then
            visual = visual * mesh.Scale
        end

        local top = CFrame.new(0, head.Size.Y * 0.5, 0)

        if hatAtt then
            return top * hatAtt.CFrame:Inverse()
        end

        return top * CFrame.new(0, visual.Y * 0.5, 0)
    end

    local function applyHat(overlay)
        local id = hatSourceId()

        if id == '' then
            return
        end

        local head = hatHead(overlay)

        if not (head and head:IsA'BasePart') then
            return
        end

        local template = loadHat(id)

        if not template then
            if not hatWarned[id] then
                hatWarned[id] = true

                pcall(function()
                    ac:Notify{
                        Title = '头顶帽子',
                        Content = '无法加载帽子模型 ID ' .. id,
                        Duration = 4,
                    }
                end)
            end

            return
        end

        local handle = template:Clone()
        local width = math.max(head.Size.X, head.Size.Z)
        local scale = (width / 2) * hatScale()

        handle.Name = 'ZbHatHandle'

        if math.abs(scale - 1) > 0.02 then
            scale = math.clamp(scale, 0.25, 6)

            local holder = Instance.new'Model'

            holder.Name = 'ZbHatScale'
            handle.Parent = holder
            holder.PrimaryPart = handle

            local scaled = pcall(function()
                holder:ScaleTo(scale)
            end)

            handle.Parent = overlay

            if not scaled then
                handle.Size = handle.Size * scale

                for hatIndex, child in ipairs(handle:GetDescendants()) do
                    if child:IsA'SpecialMesh' and not handle:IsA'MeshPart' then
                        child.Scale = child.Scale * scale
                    end
                end
            end

            pcall(function()
                holder:Destroy()
            end)
        else
            handle.Parent = overlay
        end

        handle.Anchored = false
        handle.CanCollide, handle.CanQuery, handle.CanTouch = false, false, false
        handle.Massless, handle.CastShadow = true, false

        local offset = hatOffset(head, handle)

        handle.CFrame = head.CFrame * offset

        local weld = Instance.new'Weld'

        weld.Name = 'ZbHatWeld'
        weld.Part0, weld.Part1 = head, handle
        weld.C0, weld.C1 = offset, CFrame.new()
        weld.Parent = handle
    end

    local function C(br)
        local bs = v()

        if not bs then
            return
        end

        local bt = bs:Clone()

        bt.Name = 'ZbCharacterOverlay'

        for bu, bv in ipairs(bt:GetDescendants())do
            if bv:IsA'Humanoid' and not q() then
                pcall(function()
                    bv.EvaluateStateMachine = false
                    bv.RequiresNeck = false
                    bv.BreakJointsOnDeath = false
                    bv.PlatformStand = true
                    bv.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
                    bv.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
                end)
            elseif bv:IsA'Humanoid' or bv:IsA'LuaSourceContainer' or bv:IsA'AnimationController' or bv:IsA'Animator' then
                bv:Destroy()
            elseif bv:IsA'Motor6D' then
                if bv.Part1 == nil or bp[bv.Part1.Name] or bv.Part1.Name == 'HumanoidRootPart' then
                    bv:Destroy()
                end
            elseif bv:IsA'BasePart' then
                bv.Anchored, bv.CanCollide, bv.CanQuery, bv.CanTouch = false, false, false, false
                bv.Massless, bv.CastShadow = true, false
            end
        end

        local staticOk = false

        if isIdSource(bl.source) then
            local matched = false

            for bu, bv in ipairs(bt:GetChildren())do
                if bv:IsA'BasePart' then
                    local bw = bn[bv.Name]
                    local bx = br:FindFirstChild(bp[bv.Name] and bv.Name or bw and bw[1] or '')

                    if bx and bx:IsA'BasePart' then
                        matched = true

                        break
                    end
                end
            end

            if not matched then
                -- 静态模型：清掉自带关节，整体缩放后焊到 HumanoidRootPart
                for bu, bv in ipairs(bt:GetDescendants())do
                    if bv:IsA'Motor6D' or bv:IsA'Weld' or bv:IsA'WeldConstraint' then
                        bv:Destroy()
                    end
                end

                local root = br:FindFirstChild'HumanoidRootPart'
                local primary

                if root then
                    local mn, mx

                    for bu, bv in ipairs(bt:GetDescendants())do
                        if bv:IsA'BasePart' then
                            local half = bv.Size * 0.5
                            local a, b = bv.Position - half, bv.Position + half

                            mn = mn and Vector3.new(math.min(mn.X, a.X), math.min(mn.Y, a.Y), math.min(mn.Z, a.Z)) or a
                            mx = mx and Vector3.new(math.max(mx.X, b.X), math.max(mx.Y, b.Y), math.max(mx.Z, b.Z)) or b
                        end
                    end

                    local size = (mn and mx) and (mx - mn) or Vector3.new(1, 1, 1)
                    local scale = (size.Y > 0.01) and (6 / size.Y) or 1
                    local center = mn and ((mn + mx) * 0.5)

                    if center and scale ~= 1 then
                        for bu, bv in ipairs(bt:GetDescendants())do
                            if bv:IsA'BasePart' then
                                bv.Size = bv.Size * scale
                                bv.Position = center + (bv.Position - center) * scale
                            end
                        end
                    end

                    for bu, bv in ipairs(bt:GetDescendants())do
                        if bv:IsA'BasePart' then
                            primary = bv

                            break
                        end
                    end
                end

                if root and primary then
                    for bu, bv in ipairs(bt:GetDescendants())do
                        if bv:IsA'BasePart' and bv ~= primary then
                            local bw = Instance.new'WeldConstraint'

                            bw.Part0, bw.Part1 = primary, bv
                            bw.Parent = bv
                        end
                    end

                    primary.CFrame = root.CFrame * CFrame.new(0, -2, 0)

                    local bw = Instance.new'WeldConstraint'

                    bw.Name = 'ZbStaticRootWeld'
                    bw.Part0, bw.Part1 = root, primary
                    bw.Parent = bt

                    staticOk = true
                end
            end
        end

        local bu = {}

        if not staticOk then
            for bv, bw in ipairs(bt:GetChildren())do
                if bw:IsA'BasePart' then
                    local bx = bn[bw.Name]
                    local by = br:FindFirstChild(bp[bw.Name] and bw.Name or bx and bx[1] or '')

                    if by and by:IsA'BasePart' then
                        local bz = bx and bx[2] or CFrame.new()

                        bw.CFrame = by.CFrame * bz

                        local bA = Instance.new'Weld'

                        bA.Part0, bA.Part1, bA.C0 = by, bw, bz
                        bA.Parent = bw
                        bu[bw] = {by, bz}
                    else
                        bw:Destroy()
                    end
                end
            end
            for bv, bw in ipairs(bt:GetChildren())do
                if bw:IsA'Accessory' then
                    local bx = bw:FindFirstChild'Handle'
                    local by, bz = bx and bx:FindFirstChildOfClass'Attachment', false

                    if by then
                        for bA, bB in pairs(bu)do
                            local bC = bA:FindFirstChild(by.Name)
                            local bD = bC and (bC:IsA'Attachment' and bB[1])

                            if bD then
                                for bE, bF in ipairs(bx:GetChildren())do
                                    if bF:IsA'JointInstance' then
                                        bF:Destroy()
                                    end
                                end

                                local bE = (bB[2] * bC.CFrame) * by.CFrame:Inverse()

                                bx.CFrame = bD.CFrame * bE

                                local bF = Instance.new'Weld'

                                bF.Part0, bF.Part1, bF.C0 = bD, bx, bE
                                bF.Parent = bx
                                bz = true

                                break
                            end
                        end
                    end
                    if not bz then
                        bw:Destroy()
                    end
                end
            end
        end -- staticOk

        -- 隐藏模型自带的手套：拆掉名字里带 Glove / 手套 / Wrap 的配件或部件，
        -- 原角色身上的手套则在下面统一被隐藏（bq 不再豁免 LeftGlove / RightGlove）
        for bA, bB in ipairs(bt:GetDescendants())do
            if bB:IsA'Accessory' or bB:IsA'BasePart' or bB:IsA'Decal' or bB:IsA'Texture' then
                local bC = bB.Name

                if bC == 'LeftGlove' or bC == 'RightGlove' or (bC:find'Glove' ~= nil) or (bC:find'手套' ~= nil) or (bC:find'Wrap' ~= nil) then
                    bB:Destroy()
                end
            end
        end

        local bv = {}

        for bw, bx in ipairs(br:GetDescendants())do
            if (bx:IsA'BasePart' or bx:IsA'Decal' or bx:IsA'Texture') and not bq[bx.Name] then
                local bG = {
                    t = bx.Transparency,
                }

                if bx:IsA'BasePart' then
                    bG.m = bx.LocalTransparencyModifier

                    pcall(function()
                        bx.LocalTransparencyModifier = 1
                    end)
                end

                bv[bx] = bG
                bx.Transparency = 1
            end
        end

        pcall(applyHat, bt)

        bt.Parent = br
        bo[br] = {
            key = K(),
            overlay = bt,
            hidden = bv,
        }
    end
    local function Q()
        bl.gen = bl.gen + 1

        local br, bs = bl.gen, (bl.user:gsub('^%s+', '')):gsub('%s+$', '')

        if bl.source ~= 'Roblox Avatar' or bs == '' then
            return
        end
        if bl.avatar and bl.avatarFor == bs then
            return
        end

        bl.avatar, bl.avatarFor = nil, nil

        task.spawn(function()
            local bt, bu = pcall(function()
                local bt = tonumber(bs) or u:GetUserIdFromNameAsync(bs)
                local bu = u:GetHumanoidDescriptionFromUserId(bt)

                bu.Head, bu.Torso, bu.LeftArm, bu.RightArm, bu.LeftLeg, bu.RightLeg = 0, 0, 0, 0, 0, 0
                bu.BodyTypeScale, bu.ProportionScale = 0, 0
                bu.HeightScale, bu.WidthScale, bu.DepthScale, bu.HeadScale = 1, 1, 1, 1

                return u:CreateHumanoidModelFromDescription(bu, Enum.HumanoidRigType.R15)
            end)

            if br ~= bl.gen or aa.unloaded then
                return
            end
            if bt and bu then
                bl.avatar, bl.avatarFor = bu, bs
            else
                if setthreadidentity then
                    pcall(setthreadidentity, 8)
                end

                pcall(function()
                    ac:Notify{
                        Title = '角色替换',
                        Content = "无法加载该用户的头像：'" .. (bs .. "'"),
                        Duration = 4,
                    }
                end)
            end
        end)
    end

    local br = false

    local function a()
        if br then
            return
        end

        br = true

        pcall(function()
            if not isfolder'zaml' then
                makefolder'zaml'
            end
            if not isfolder(bm) then
                makefolder(bm)
            end

            for bs, bt in ipairs{
                'Zamlblox/characters',
                'zaml/bloxstrike/characters',
            }do
                if isfolder(bt) then
                    for bu, bv in ipairs(listfiles(bt))do
                        local bw = bv:match'([^/\\]+)$'

                        if bw and ((bw:lower()):match'%.rbxmx?$' and not isfile(bm .. ('/' .. bw))) then
                            writefile(bm .. ('/' .. bw), readfile(bv))
                        end
                    end
                end
            end
        end)
    end
    local function T()
        a()

        local bs = {}

        pcall(function()
            if isfolder and not isfolder(bm) then
                if not isfolder'zaml/bloxstrike' then
                    if not isfolder'zaml' then
                        makefolder'zaml'
                    end

                    makefolder'zaml/bloxstrike'
                end

                makefolder(bm)
            end

            for bt, bu in ipairs(listfiles(bm))do
                local bv = bu:match'([^/\\]+)$'

                if bv and (bv:lower()):match'%.rbxmx?$' then
                    bs[#bs + 1] = bv
                end
            end
        end)
        table.sort(bs)

        if #bs == 0 then
            bs[1] = '（无文件）'
        end

        return bs
    end
    local function loadAssetById(bs)
        local bt = tonumber(bs)

        if not bt or bt <= 0 then
            return nil
        end

        local bu, bv = pcall(function()
            return game:GetObjects('rbxassetid://' .. tostring(bt))
        end)

        local bw = bu and type(bv) == 'table' and bv[1]

        if not bw then
            local bx, by = pcall(function()
                return game:GetService'InsertService':LoadAsset(bt)
            end)
            bw = bx and by
        end

        if bw and not bw:IsA'Model' then
            bw = bw:FindFirstChildWhichIsA('Model', true)
        end
        if bw and bw:IsA'Model' and not bw:FindFirstChildWhichIsA('BasePart', true) then
            bw = nil
        end

        return bw
    end
    local function w()
        local presetId = PRESET[bl.source]

        if bl.source ~= 'Custom Model' and not presetId then
            return
        end

        local bs = bl.file
        local assetId = presetId or (bl.assetId or ''):gsub('%s+', '')
        local key

        if assetId ~= '' then
            key = 'id:' .. (assetId:match('%d+') or assetId)
        elseif bs and bs ~= '（无文件）' then
            key = 'file:' .. bs
        else
            return
        end
        if bl.custom and bl.customFor == key then
            return
        end

        bl.custom, bl.customFor = nil, nil

        local bw

        if key:sub(1, 3) == 'id:' then
            bw = loadAssetById(key:sub(4))
        else
            local bt, bu, bv = getthreadidentity and getthreadidentity(), pcall(function(
            )
                return game:GetObjects(getcustomasset(bm .. ('/' .. bs)))
            end)

            if bt and setthreadidentity then
                pcall(setthreadidentity, bt)
            end

            bw = bu and (type(bv) == 'table' and bv[1])

            if bw and not bw:IsA'Model' then
                bw = bw:FindFirstChildWhichIsA('Model', true)
            end
        end

        if bw then
            bl.custom, bl.customFor = bw, key
        else
            pcall(function()
                ac:Notify{
                    Title = '角色模型更换',
                    Content = '无法加载 ' .. (key:sub(1, 3) == 'id:' and ('模型 ID ' .. key:sub(4)) or bs),
                    Duration = 4,
                }
            end)
        end
    end
    local function V(bs)
        local bt = bs and (bs ~= '' and aa.byName(bs)) or _
        local bu = bt and bt.Character

        if not (bu and type(saveinstance) == 'function') then
            return false, '没有角色或缺少 saveinstance'
        end

        c()

        for bv, bw in ipairs(bu:GetDescendants())do
            pcall(function()
                bw.Archivable = true
            end)
        end

        bu.Archivable = true

        local bv = bu:Clone()

        if not bv then
            return false, '无法克隆角色'
        end

        for bw, bx in ipairs(bv:GetDescendants())do
            if bx:IsA'LuaSourceContainer' or bx:IsA'Sound' or bx:IsA'BillboardGui' or bx:IsA'Highlight' then
                bx:Destroy()
            elseif bx:IsA'BasePart' then
                bx.Anchored = true
            end
        end

        local bw = 0

        pcall(function()
            if not isfolder'zaml/bloxstrike' then
                if not isfolder'zaml' then
                    makefolder'zaml'
                end

                makefolder'zaml/bloxstrike'
            end
            if not isfolder(bm) then
                makefolder(bm)
            end

            for bx, by in ipairs(listfiles(bm))do
                local bz = tonumber((by:match'([^/\\]+)$' or ''):match'^(%d+)%.rbxmx?$')

                if bz and bz > bw then
                    bw = bz
                end
            end
        end)

        local bx, by = tostring(bw + 1), tostring(bt.Name)

        bv.Name = bx

        local bz = 'zb_charsave_' .. tostring(math.random(100000, 999999))

        task.spawn(function()
            local bA, bB, bC = pcall(saveinstance, bv, {
                FileName = bz,
                mode = 'model',
            }), nil, os.clock() + 30

            while bA and (os.clock() < bC and not bB) do
                for bD, bE in ipairs{
                    '.rbxmx',
                    '.rbxm',
                }do
                    if isfile(bz .. bE) then
                        bB = bz .. bE
                    end
                end

                if not bB then
                    task.wait(0.25)
                end
            end

            local bD = '保存失败'

            if bB then
                local bE, bF = -1, 0

                while bF < 3 do
                    local bG, bH = pcall(readfile, bB)
                    local bI = bG and #bH or -1

                    if bI == bE and bI > 0 then
                        bF = bF + 1
                    else
                        bF = 0
                    end

                    bE = bI

                    task.wait(0.2)
                end

                pcall(function()
                    if not isfolder'zaml/bloxstrike' then
                        if not isfolder'zaml' then
                            makefolder'zaml'
                        end

                        makefolder'zaml/bloxstrike'
                    end
                    if not isfolder(bm) then
                        makefolder(bm)
                    end

                    writefile(bm .. ('/' .. (bx .. bB:match'%.%w+$')), readfile(bB))
                    delfile(bB)
                end)

                bD = '已保存 ' .. (by .. (' 为 ' .. (bx .. (bB:match'%.%w+$' .. (' 到 ' .. bm)))))
            end

            pcall(function()
                bv:Destroy()
            end)

            if setthreadidentity then
                pcall(setthreadidentity, 8)
            end

            pcall(function()
                ac:Notify{
                    Title = '角色模型更换',
                    Content = bD,
                    Duration = 5,
                }
            end)

            if bl.refreshFiles then
                pcall(bl.refreshFiles)
            end
        end)

        return true
    end
    local function e(bs)
        if bs == _ then
            return bl.target == 'Self' or bl.target == 'Everyone'
        end
        if bl.target == 'Everyone' then
            return true
        end

        local bt = k(bs)

        return bl.target == 'Enemies' and not bt or bl.target == 'Teammates' and bt
    end

    local bs, bt = {}, {}

    local function n()
        for bu, bv in pairs(bs)do
            pcall(function()
                bu.Transparency = bv
            end)
        end
        for bu in pairs(bt)do
            pcall(function()
                bu:Destroy()
            end)
        end

        bs, bt = {}, {}
    end
    local function G()
        local bu, bv = aC.vmModel, bl.on and (q() and (bl.target == 'Self' or bl.target == 'Everyone'))

        if not (bv and (bu and bu.Parent)) then
            if next(bs) or next(bt) then
                n()
            end

            return
        end

        local bw = bl.source == 'IDF'

        if bw and next(bs) then
            for bx, by in pairs(bs)do
                pcall(function()
                    bx.Transparency = by
                end)
            end

            bs = {}
        elseif not bw and next(bt) then
            for bx in pairs(bt)do
                pcall(function()
                    bx:Destroy()
                end)
            end

            bt = {}
        end

        for bx, by in ipairs{
            'Left Arm',
            'Right Arm',
        }do
            local bz = bu:FindFirstChild(by)

            if bz then
                local bA = bz:FindFirstChild'Sleeve'

                if bw and not bA then
                    local bB = L.Assets:FindFirstChild'Sleeves'
                    local bC = bB and bB:FindFirstChild'IDF'
                    local bD = bC and bC:FindFirstChild(by)

                    if bD then
                        local bE, bF, bG = getthreadidentity and getthreadidentity(), pcall(function(
                        )
                            return (require(L.Database.Components.Common.AttachGlovesToViewmodel))({bD}, bu)
                        end)

                        if bE and setthreadidentity then
                            pcall(setthreadidentity, bE)
                        end
                        if bF and type(bG) == 'table' then
                            for bH, bI in ipairs(bG)do
                                bI.Name = 'Sleeve'
                                bt[bI] = true
                            end
                        end
                    end
                elseif not bw and (bA and (not bt[bA] and bA.Transparency < 1)) then
                    bs[bA] = bA.Transparency
                    bA.Transparency = 1
                end
            end
        end
    end

    aa.onUnload(function()
        c()
        n()
    end)

    local bu = 0

    aa.connect(O.Heartbeat, function()
        local bv = os.clock()

        if bv - bu < 0.3 then
            return
        end

        bu = bv

        pcall(G)

        if not (bl.on and v()) then
            if next(bo) then
                c()
            end

            return
        end

        local bw = {}

        local function I(bx, by)
            if not (bx and (bx:IsDescendantOf(workspace) and bx:FindFirstChild'UpperTorso')) then
                return
            end
            if not (by and e(by)) then
                return
            end

            bw[bx] = true

            local bz = bo[bx]

            if bz and (bz.key ~= K() or not bz.overlay.Parent) then
                N(bx)

                bz = nil
            end
            if not bz then
                pcall(C, bx)
            else
                for bA in pairs(bz.hidden)do
                    if bA.Parent then
                        bA.Transparency = 1

                        pcall(function()
                            bA.LocalTransparencyModifier = 1
                        end)
                    end
                end
            end
        end

        for bx, by in ipairs(aa.entities())do
            local bz = by.Character

            if bz and not bz:GetAttribute'Dead' then
                I(bz, by)
            end
        end

        local bx = workspace:FindFirstChild'Debris'

        if bx then
            for by, bz in ipairs(bx:GetChildren())do
                if bz:IsA'Model' and bz:GetAttribute'CharacterType' ~= nil then
                    local bA = bz.Name:gsub('^__PreparedRagdoll_', '')

                    I(bz, aa.byName(bA))
                end
            end
        end

        for by in pairs(bo)do
            if not bw[by] then
                N(by)
            end
        end
    end)

    -- 每帧重藏原角色：游戏会重置部件透明度/局部透明修正，靠这个压住
    aa.connect(O.RenderStepped, function()
        if not (bl.on and next(bo)) then
            return
        end

        for br in pairs(bo)do
            local bs = bo[br]

            for bt, bu in pairs(bs.hidden)do
                if bt.Parent then
                    bt.Transparency = 1

                    if bu.m ~= nil then
                        pcall(function()
                            bt.LocalTransparencyModifier = 1
                        end)
                    end
                end
            end
        end
    end)
    bk:Toggle{
        Title = '角色模型',
        Value = false,
        Flag = 'charChanger',
        Callback = function(bv)
            bl.on = bv

            c()
        end,
    }
    bk:Dropdown{
        Title = '替换对象',
        Values = {
            'Self',
            'Enemies',
            'Teammates',
            'Everyone',
        },
        Value = 'Self',
        Flag = 'charChangerTarget',
        Callback = function(bv)
            bl.target = type(bv) == 'table' and bv[1] or bv

            c()
        end,
    }
    bk:Dropdown{
        Title = '角色模型',
        Values = {
            'Anarchist',
            'IDF',
            'Roblox Avatar',
            'Custom Model',
            'Tung Tung Sahur',
            '大卫',
            '我们之中',
            'C00LKIDD（赞助者）',
        },
        Value = 'Anarchist',
        Flag = 'charChangerModel',
        Callback = function(bv)
            bl.source = type(bv) == 'table' and bv[1] or bv

            c()
            Q()
            w()
        end,
    }

    bk:Input{
        Title = '自定义模型 ID',
        Value = '',
        Placeholder = '资产 ID，如 83138270236341（留空用文件）',
        Flag = 'charChangerId',
        Callback = function(bv)
            bl.assetId = tostring(bv or '')

            c()
            w()
        end,
    }

    local bv = bk:Dropdown{
        Title = '备用模型文件（ID 为空时）',
        Values = T(),
        Value = (T())[1],
        Flag = 'charChangerFile',
        Callback = function(bv)
            bl.file = type(bv) == 'table' and bv[1] or bv

            c()
            w()
        end,
    }

    bl.file = (T())[1]

    local hatBox = bk:Dropdown{
        Title = '头顶帽子',
        Desc = '开启角色模型更换后生效：圣诞帽 15780789636 / 高顶帽 11870310728',
        Values = {
            '无',
            '圣诞帽',
            '高顶帽',
        },
        Value = '无',
        Flag = 'charChangerHat',
        Callback = function(bx)
            bl.hat = type(bx) == 'table' and bx[1] or bx

            c()
        end,
    }

    hatElement = hatBox

    hatScaleElement = bk:Slider{
        Title = '帽子大小',
        Desc = '头顶帽子的缩放倍数（0.5～3 倍），默认 1.5 倍',
        Value = {
            Min = 0.5,
            Max = 3,
            Default = 1.5,
        },
        Step = 0.1,
        Suffix = 'x',
        Flag = 'charChangerHatScale',
        Callback = function(bx)
            bl.hatScale = bx

            c()
        end,
    }

    function bl.refreshFiles()
        local bw = T()

        pcall(function()
            bv:Refresh(bw)
        end)

        if not table.find(bw, bl.file) then
            bl.file = bw[1]
        end
    end

    bk:Button{
        Title = '刷新模型文件',
        Callback = function()
            bl.refreshFiles()
        end,
    }

    local bw = ''

    bk:Input{
        Title = '保存谁',
        Value = '',
        Placeholder = '玩家名（留空=自己）',
        Callback = function(bx)
            bw = tostring(bx or '')
        end,
    }
    bk:Button{
        Title = '保存角色',
        Callback = function()
            local bx, by = V(bw)

            if not bx then
                pcall(function()
                    ac:Notify{
                        Title = '角色模型更换',
                        Content = '无法保存：' .. tostring(by),
                        Duration = 4,
                    }
                end)
            end
        end,
    }
    bk:Input{
        Title = '头像账号',
        Value = '',
        Placeholder = '用户名或用户 ID',
        Flag = 'charChangerUser',
        Callback = function(bx)
            bx = tostring(bx or '')

            if bx == bl.user then
                return
            end

            bl.user = bx

            c()
            Q()
        end,
    }
end
do
    local bl, bm, bn, bo, bp, bq, br = Color3.fromRGB(88, 170, 255), false, false, false, false, Color3.fromRGB(125, 125, 135), Color3.fromRGB(235, 235, 240)

    local function y(bs)
        return string.format('#%02X%02X%02X', math.floor(bs.R * 255 + 0.5), math.floor(bs.G * 255 + 0.5), math.floor(bs.B * 255 + 0.5))
    end

    local bs = Instance.new'Frame'

    bs.Name = 'ZamlbloxWatermark'
    bs.AnchorPoint = Vector2.new(1, 0)
    bs.Position = UDim2.new(1, -14, 0, 120)
    bs.Size = UDim2.fromOffset(0, 26)
    bs.AutomaticSize = Enum.AutomaticSize.X
    bs.BackgroundColor3 = Color3.fromRGB(13, 13, 17)
    bs.BackgroundTransparency = 0.1
    bs.BorderSizePixel = 0
    bs.Visible = false
    bs.Parent = aL;
    (Instance.new('UICorner', bs)).CornerRadius = UDim.new(0, 4)

    local bt = Instance.new('UIPadding', bs)

    bt.PaddingLeft, bt.PaddingRight = UDim.new(0, 10), UDim.new(0, 10)

    local bu = Instance.new'Frame'

    bu.Position = UDim2.new(0, -10, 0, 0)
    bu.Size = UDim2.new(1, 20, 0, 2)
    bu.BorderSizePixel = 0
    bu.Parent = bs

    local bv = Instance.new('UIGradient', bu)

    bv.Transparency = NumberSequence.new{
        NumberSequenceKeypoint.new(0, 1),
        NumberSequenceKeypoint.new(0.5, 0),
        NumberSequenceKeypoint.new(1, 1),
    }

    local bw = Instance.new'TextLabel'

    bw.Size = UDim2.new(0, 0, 1, 0)
    bw.AutomaticSize = Enum.AutomaticSize.X
    bw.BackgroundTransparency = 1
    bw.Font = Enum.Font.GothamMedium
    bw.TextSize = 13
    bw.TextColor3 = br
    bw.RichText = true
    bw.Parent = bs

    local bx = Instance.new'Frame'

    bx.AnchorPoint = Vector2.new(0.5, 0)
    bx.Position = UDim2.new(0.5, 0, 0.5, 28)
    bx.Size = UDim2.fromOffset(160, 0)
    bx.AutomaticSize = Enum.AutomaticSize.Y
    bx.BackgroundTransparency = 1
    bx.Parent = aL

    local by = Instance.new('UIListLayout', bx)

    by.HorizontalAlignment = Enum.HorizontalAlignment.Center
    by.SortOrder = Enum.SortOrder.LayoutOrder

    local bz = {}

    local function b(bA)
        local bB = bz[bA]

        if bB then
            return bB
        end

        bB = Instance.new'TextLabel'
        bB.LayoutOrder = bA
        bB.Size = UDim2.fromOffset(160, 14)
        bB.BackgroundTransparency = 1
        bB.Font = Enum.Font.GothamBold
        bB.TextSize = 12
        bB.TextStrokeTransparency = 0.45
        bB.Visible = false
        bB.Parent = bx
        bz[bA] = bB

        return bB
    end

    local bA = Instance.new'TextLabel'

    bA.AnchorPoint = Vector2.new(0.5, 0.5)
    bA.Position = UDim2.fromScale(0.5, 0.63)
    bA.Size = UDim2.fromOffset(120, 22)
    bA.BackgroundTransparency = 1
    bA.Font = Enum.Font.GothamBold
    bA.TextSize = 18
    bA.TextStrokeTransparency = 0.4
    bA.Visible = false
    bA.Parent = aL

    local bB = {}

    for bC, bD in pairs{
        Left = {
            '<',
            -62,
            0,
        },
        Right = {
            '>',
            62,
            0,
        },
        Back = {
            'v',
            0,
            62,
        },
    }do
        local bE = Instance.new'TextLabel'

        bE.AnchorPoint = Vector2.new(0.5, 0.5)
        bE.Position = UDim2.new(0.5, bD[2], 0.5, bD[3])
        bE.Size = UDim2.fromOffset(26, 26)
        bE.BackgroundTransparency = 1
        bE.Font = Enum.Font.GothamBlack
        bE.TextSize = 22
        bE.Text = bD[1]
        bE.TextStrokeTransparency = 0.5
        bE.Visible = false
        bE.Parent = aL
        bB[bC] = bE
    end

    local bC, bD, bE, bF, bG = 0, 0, os.clock(), 0
    local bH = 0

    aa.connect(O.RenderStepped, function(bI)
        bC = bC + 1

        local bJ, bK = os.clock(), _.Character
        local bL = bK and bK:FindFirstChild'HumanoidRootPart'

        if bL and bI > 0 then
            local bM = bL.Position

            if bG then
                local bN = bM - bG
                local bO = math.sqrt(bN.X * bN.X + bN.Z * bN.Z) / bI

                if bO < 200 then
                    bF = bF + (bO - bF) * math.min(bI * 12, 1)
                end
            end

            bG = bM
        else
            bG, bF = nil, 0
        end

        bA.Visible = bo and bL ~= nil

        if bA.Visible then
            bA.Text = tostring(math.floor(bF + 0.5))
            bA.TextColor3 = br:Lerp(bl, math.clamp((bF - 17) / 8, 0, 1))
        end
        if bJ - bH < 0.12 then
            return
        end

        bH = bJ

        if bJ - bE >= 0.5 then
            bD = math.floor(bC / (bJ - bE) + 0.5)
            bC, bE = 0, bJ
        end

        bs.Visible = bm

        if bm then
            bu.BackgroundColor3 = bl

            local bM = 0

            pcall(function()
                bM = math.floor(_:GetNetworkPing() * 1000 + 0.5)
            end)

            local bN = '  <font color="#55555F">|</font>  '

            bw.Text = '<b>zaml<font color="' .. (y(bl) .. ('">blox</font></b>' .. (bN .. (_.Name .. (bN .. (bD .. (' FPS' .. (bN .. (bM .. (' MS' .. (bN .. os.date'%H:%M')))))))))))
        end

        local bM = {}

        if bn then
            local bN = a7.server

            if aC.rage then
                local bO = aC.rageStatus

                bM[#bM + 1] = {
                    bO and '暴力  ' .. bO or '暴力',
                    (bO == '开火' or bO == nil) and bl or br,
                }
            end
            if aC.silentAim and not aC.rage then
                bM[#bM + 1] = {
                    '静默',
                    bl,
                }
            end
            if aC.minDmgOverride then
                bM[#bM + 1] = {
                    '伤害 ' .. aC.minDmgOverrideValue,
                    br,
                }
            end
            if aC.forceBody then
                bM[#bM + 1] = {
                    '身体',
                    br,
                }
            end
            if aC.bulletTp then
                bM[#bM + 1] = {
                    '弹传',
                    br,
                }
            end
            if aC.tapKill then
                bM[#bM + 1] = {
                    '点射 ' .. aC.maxTaps,
                    br,
                }
            end
            if aC.doubleTap then
                bM[#bM + 1] = {
                    '双发',
                    aC.rageRemote and br or bq,
                }
            end
            if aC.backtrack then
                bM[#bM + 1] = {
                    '回溯',
                    bN and bq or br,
                }
            end
            if aC.forwardTrack then
                bM[#bM + 1] = {
                    '前追',
                    bN and bq or br,
                }
            end
            if aC.wallbang or aC.wallLimit then
                bM[#bM + 1] = {
                    '穿墙',
                    bN and bq or br,
                }
            end
            if aC.killAll or aC.loopKill then
                bM[#bM + 1] = {
                    '击杀',
                    Color3.fromRGB(255, 86, 110),
                }
            end
            if aC.aa then
                bM[#bM + 1] = {
                    aC.aaManual and '反自瞄 ' .. aC.aaManual:upper() or '反自瞄',
                    br,
                }
            end
            if aC.rapidFire then
                bM[#bM + 1] = {
                    '速射',
                    br,
                }
            end
        end

        for bN, bO in ipairs(bM)do
            local bP = b(bN)

            bP.Text, bP.TextColor3, bP.Visible = bO[1], bO[2], true
        end

        for bN = #bM + 1, #bz, 1 do
            bz[bN].Visible = false
        end

        local bN = bp and aC.aa

        for bO, bP in pairs(bB)do
            bP.Visible = bN

            if bN then
                local bQ = aC.aaManual == bO

                bP.TextColor3 = bQ and bl or br
                bP.TextTransparency = bQ and 0 or 0.65
            end
        end
    end)
end
do
    local bl = {}

    for bm = 1, 4, 1 do
        local bn = Instance.new'Frame'

        bn.AnchorPoint = Vector2.new(0.5, 0.5)
        bn.BorderSizePixel = 0
        bn.Visible = false
        bn.Parent = aL

        local bo = Instance.new('UIStroke', bn)

        bo.Color = Color3.new(0, 0, 0)
        bo.Thickness = 1
        bl[bm] = {
            f = bn,
            st = bo,
        }
    end

    aa.connect(O.RenderStepped, function()
        local bm = p()
        local bn = aC.xhair and not (bm and bm.IsAiming)

        for bo, bp in ipairs(bl)do
            local bq = bn and not (aC.xhairT and bo == 3)

            bp.f.Visible = bq

            if bq then
                local br, bs = bo <= 2, (bo % 2 == 1 and -1 or 1) * (aC.xhairGap + aC.xhairLen / 2)

                bp.f.Size = br and UDim2.fromOffset(aC.xhairLen, aC.xhairThick) or UDim2.fromOffset(aC.xhairThick, aC.xhairLen)
                bp.f.Position = br and UDim2.new(0.5, bs, 0.5, 0) or UDim2.new(0.5, 0, 0.5, bs)
                bp.f.BackgroundColor3 = aC.xhairColor
                bp.st.Enabled = aC.xhairOutline
            end
        end
    end)

    local function E(bm)
        local bn = Instance.new'Frame'

        bn.AnchorPoint = Vector2.new(0.5, 0.5)
        bn.Position = UDim2.fromScale(0.5, 0.5)
        bn.Size = UDim2.fromOffset(60, 60)
        bn.BackgroundTransparency = 1
        bn.Parent = bm

        local bo, bp = Instance.new('UIScale', bn), {}

        for bq = 1, 4, 1 do
            local br = Instance.new'Frame'

            br.AnchorPoint = Vector2.new(0.5, 0.5)
            br.BorderSizePixel = 0
            br.BackgroundTransparency = 1
            br.Parent = bn

            local bs = Instance.new('UIStroke', br)

            bs.Color = Color3.new(0, 0, 0)
            bs.Thickness = 1
            bs.Transparency = 1
            bp[bq] = {
                f = br,
                st = bs,
            }
        end

        local bq = Instance.new'Frame'

        bq.AnchorPoint = Vector2.new(0.5, 0.5)
        bq.Position = UDim2.fromScale(0.5, 0.5)
        bq.BackgroundTransparency = 1
        bq.Visible = false
        bq.Parent = bn;
        (Instance.new('UICorner', bq)).CornerRadius = UDim.new(1, 0)

        local br = Instance.new('UIStroke', bq)

        br.Transparency = 1

        local bs = Instance.new'TextLabel'

        bs.AnchorPoint = Vector2.new(0.5, 0)
        bs.Size = UDim2.fromOffset(80, 16)
        bs.BackgroundTransparency = 1
        bs.Font = Enum.Font.GothamBold
        bs.TextSize = 13
        bs.TextStrokeTransparency = 1
        bs.TextTransparency = 1
        bs.Parent = bn

        return {
            box = bn,
            scale = bo,
            lines = bp,
            ring = bq,
            ringStroke = br,
            text = bs,
            tweens = {},
        }
    end

    local bm = 0.7071

    local function x(bn, bo, bp, bq, br)
        if bn == 'Plus' then
            local bs, bt, bu = br + bp / 2, ({
                {
                    -1,
                    0,
                },
                {1, 0},
                {
                    0,
                    -1,
                },
                {0, 1},
            })[bo], bo <= 2

            return bt[1] * bs, bt[2] * bs, bu and bp or bq, bu and bq or bp, 0
        elseif bn == 'Square' then
            local bs = br + bp

            if bo == 1 then
                return 0, -bs, bs * 2 + bq, bq, 0
            end
            if bo == 2 then
                return 0, bs, bs * 2 + bq, bq, 0
            end
            if bo == 3 then
                return -bs, 0, bq, bs * 2 + bq, 0
            end

            return bs, 0, bq, bs * 2 + bq, 0
        end

        local bs, bt, bu = bo % 2 == 1 and -1 or 1, bo <= 2 and -1 or 1, (br + bp / 2) * bm

        return bs * bu, bt * bu, bp, bq, bs * bt > 0 and 45 or -45
    end
    local function R(bn, bo, bp, bq)
        for br, bs in ipairs(bn.tweens)do
            pcall(function()
                bs:Cancel()
            end)
        end

        bn.tweens = {}

        local br, bs, bt, bu, bv, bw, bx = math.max(aC.hitMarkerTime, 0.05), aC.hitMarkerSize, aC.hitMarkerThick, aC.hitMarkerGap, aC.hitMarkerShape, aC.hitMarkerAnim, bp and aC.hitMarkerKillScale or 1
        local by, bz, bA = TweenInfo.new(br, Enum.EasingStyle.Quad, Enum.EasingDirection.In), TweenInfo.new(br, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), TweenInfo.new(math.min(br, 0.18), Enum.EasingStyle.Back, Enum.EasingDirection.Out)

        local function N(bB, bC, bD)
            local bE = ap:Create(bB, bC, bD)

            bn.tweens[#bn.tweens + 1] = bE

            bE:Play()
        end

        bn.box.Rotation = 0
        bn.scale.Scale = bw == 'Shrink' and bx * 2.2 or bx

        if bw == 'Shrink' then
            N(bn.scale, bA, {Scale = bx})
        end
        if bw == 'Spin' then
            N(bn.box, bz, {Rotation = 90})
        end

        local bB, bC = aC.hitMarkerOutline and 0.3 or 1, bv == 'Circle'

        bn.ring.Visible = bC

        if bC then
            local bD = (bu + bs) * 2

            bn.ring.Size = UDim2.fromOffset(bD, bD)
            bn.ringStroke.Color = bo
            bn.ringStroke.Thickness = bt
            bn.ringStroke.Transparency = 0

            N(bn.ringStroke, by, {Transparency = 1})

            if bw == 'Expand' then
                N(bn.ring, bz, {
                    Size = UDim2.fromOffset(bD * 2.4, bD * 2.4),
                })
            end
        end

        for bD, bE in ipairs(bn.lines)do
            bE.f.Visible = not bC

            if not bC then
                local bF, bG, bH, bI, bJ = x(bv, bD, bs, bt, bu)

                bE.f.Size = UDim2.fromOffset(bH, bI)
                bE.f.Rotation = bJ
                bE.f.Position = UDim2.new(0.5, bF, 0.5, bG)
                bE.f.BackgroundColor3 = bo
                bE.f.BackgroundTransparency = 0
                bE.st.Transparency = bB

                N(bE.f, by, {BackgroundTransparency = 1})
                N(bE.st, by, {Transparency = 1})

                if bw == 'Expand' then
                    N(bE.f, bz, {
                        Position = UDim2.new(0.5, bF * 2.4, 0.5, bG * 2.4),
                    })
                end
            end
        end

        local bD = aC.hitMarkerDamage and bq ~= nil

        bn.text.Visible = bD

        if bD then
            bn.text.Position = UDim2.new(0.5, 0, 0.5, (bu + bs) + 6)
            bn.text.Text = tostring(bq)
            bn.text.TextColor3 = bo
            bn.text.TextTransparency = 0
            bn.text.TextStrokeTransparency = aC.hitMarkerOutline and 0.4 or 1

            N(bn.text, by, {
                TextTransparency = 1,
                TextStrokeTransparency = 1,
            })
        end
    end

    local bn = E(aL)

    local function r(bo, bp, bq, br)
        local bs = aC.hitMarkerWhere

        if bs ~= 'Where It Landed' or not bp then
            if setthreadidentity then
                pcall(setthreadidentity, 8)
            end

            R(bn, bo, bq, br)
        end
        if bs ~= 'Crosshair' and bp then
            local bt, bu = math.max(aC.hitMarkerTime, 0.05), Instance.new'Part'

            bu.Anchored, bu.CanCollide, bu.CanQuery, bu.CanTouch = true, false, false, false
            bu.Transparency = 1
            bu.Size = Vector3.new(0.1, 0.1, 0.1)
            bu.CFrame = CFrame.new(bp)
            bu.Parent = aS

            local bv = Instance.new'BillboardGui'

            bv.Size = UDim2.fromOffset(260, 260)
            bv.ClipsDescendants = false
            bv.AlwaysOnTop = true
            bv.Adornee = bu
            bv.Parent = bu

            R(E(bv), bo, bq, br)

            if aC.hitMarkerRise > 0 then
                (ap:Create(bu, TweenInfo.new(bt, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
                    CFrame = CFrame.new(bp + Vector3.new(0, aC.hitMarkerRise, 0)),
                })):Play()
            end

            as:AddItem(bu, bt + 0.1)
        end
    end
    local function y(bo, bp)
        local bq = Instance.new'Part'

        bq.Anchored, bq.CanCollide, bq.CanQuery, bq.CanTouch = true, false, false, false
        bq.Transparency = 1
        bq.Size = Vector3.new(0.1, 0.1, 0.1)
        bq.CFrame = CFrame.new(bo)
        bq.Parent = aS

        as:AddItem(bq, bp)

        return bq
    end
    local function P(bo, bp, bq)
        local br, bs = y(bo, 1.3), Instance.new'BillboardGui'

        bs.Size = UDim2.fromOffset(120, 30)
        bs.AlwaysOnTop = true
        bs.StudsOffset = Vector3.new((math.random() - 0.5) * 1.5, 1, 0)
        bs.Adornee = br
        bs.Parent = br

        local bt = Instance.new'TextLabel'

        bt.Size = UDim2.fromScale(1, 1)
        bt.BackgroundTransparency = 1
        bt.Font = Enum.Font.GothamBlack
        bt.TextSize = 20
        bt.TextColor3 = bq
        bt.TextStrokeTransparency = 0.2
        bt.Text = bp
        bt.Parent = bs

        local bu = TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out);

        (ap:Create(bs, bu, {
            StudsOffset = bs.StudsOffset + Vector3.new(0, 3, 0),
        })):Play();
        (ap:Create(bt, bu, {
            TextTransparency = 1,
            TextStrokeTransparency = 1,
        })):Play()
    end
    local function q(bo, bp)
        local bq = Instance.new'Part'

        bq.Shape = Enum.PartType.Ball
        bq.Anchored, bq.CanCollide, bq.CanQuery, bq.CanTouch, bq.CastShadow = true, false, false, false, false
        bq.Material = Enum.Material.ForceField
        bq.Color = bp
        bq.Size = Vector3.new(1, 1, 1)
        bq.CFrame = CFrame.new(bo)
        bq.Parent = aS

        local br = Instance.new'Part'

        br.Anchored, br.CanCollide, br.CanQuery, br.CanTouch, br.CastShadow = true, false, false, false, false
        br.Material = Enum.Material.Neon
        br.Color = bp
        br.Size = Vector3.new(0.6, 60, 0.6)
        br.CFrame = CFrame.new(bo + Vector3.new(0, 27, 0))
        br.Parent = aS

        local bs = TweenInfo.new(0.6, Enum.EasingStyle.Quad, Enum.EasingDirection.Out);

        (ap:Create(bq, bs, {
            Size = Vector3.new(11, 11, 11),
            Transparency = 1,
        })):Play();
        (ap:Create(br, bs, {
            Size = Vector3.new(0.05, 60, 0.05),
            Transparency = 1,
        })):Play()
        as:AddItem(bq, 0.7)
        as:AddItem(br, 0.7)
    end

    local bo = false

    function a_.testMarker()
        local bp = U()

        aU.FilterDescendantsInstances = {
            _.Character,
            at,
        }

        local bq = workspace:Raycast(bp.Position, bp.LookVector * 300, aU)

        bo = not bo

        r(bo and aC.hitMarkerKill or aC.hitMarkerColor, bq and bq.Position or bp.Position + bp.LookVector * 30, bo, bo and 100 or 27)
    end
    function a_.onConfirm(bp, bq, br, bs, bt)
        local bu = bp == 'kill'

        if aC.hitMarker then
            r(bu and aC.hitMarkerKill or aC.hitMarkerColor, bt, bu, math.floor(br + 0.5))
        end

        local bv = bs and bs:FindFirstChild'Head'

        if not bv then
            return
        end
        if aC.dmgNumbers then
            P(bv.Position, '-' .. math.floor(br + 0.5), bu and aC.hitMarkerKill or aC.dmgColor)
        end
        if bu and aC.killFx then
            local bw = bs:FindFirstChild'HumanoidRootPart' or bv

            q(bw.Position, aC.killFxColor)
        end
    end
end

bk:Section{
    Title = '命中效果',
}
bk:Toggle{
    Title = '命中标记',
    Value = false,
    Flag = 'hitMarker',
    Callback = function(bl)
        aC.hitMarker = bl
    end,
}
bk:Colorpicker{
    Title = '命中标记颜色',
    Default = aC.hitMarkerColor,
    Flag = 'hitMarkerColor',
    Callback = function(bl)
        aC.hitMarkerColor = bl
    end,
}
bk:Colorpicker{
    Title = '击杀标记颜色',
    Default = aC.hitMarkerKill,
    Flag = 'hitMarkerKill',
    Callback = function(bl)
        aC.hitMarkerKill = bl
    end,
}
bk:Dropdown{
    Title = '命中标记位置',
    Values = {
        'Crosshair',
        'Where It Landed',
        'Both',
    },
    Value = 'Crosshair',
    Flag = 'hitMarkerWhere',
    Callback = function(bl)
        aC.hitMarkerWhere = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Dropdown{
    Title = '命中标记动画',
    Values = {
        'Fade',
        'Expand',
        'Shrink',
        'Spin',
    },
    Value = 'Fade',
    Flag = 'hitMarkerAnim',
    Callback = function(bl)
        aC.hitMarkerAnim = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Slider{
    Title = '命中标记时间 (秒)',
    Value = {
        Min = 0.1,
        Max = 3,
        Default = 0.45,
    },
    Step = 0.05,
    Flag = 'hitMarkerTime',
    Callback = function(bl)
        aC.hitMarkerTime = bl
    end,
}
bk:Dropdown{
    Title = '命中标记形状',
    Values = {
        'X',
        'Plus',
        'Square',
        'Circle',
    },
    Value = 'X',
    Flag = 'hitMarkerShape',
    Callback = function(bl)
        aC.hitMarkerShape = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Slider{
    Title = '命中标记大小',
    Value = {
        Min = 2,
        Max = 40,
        Default = 10,
    },
    Flag = 'hitMarkerSize',
    Callback = function(bl)
        aC.hitMarkerSize = bl
    end,
}
bk:Slider{
    Title = '命中标记粗细',
    Value = {
        Min = 1,
        Max = 8,
        Default = 2,
    },
    Flag = 'hitMarkerThick',
    Callback = function(bl)
        aC.hitMarkerThick = bl
    end,
}
bk:Slider{
    Title = '命中标记间隙',
    Value = {
        Min = 0,
        Max = 40,
        Default = 4,
    },
    Flag = 'hitMarkerGap',
    Callback = function(bl)
        aC.hitMarkerGap = bl
    end,
}
bk:Toggle{
    Title = '命中标记描边',
    Value = true,
    Flag = 'hitMarkerOutline',
    Callback = function(bl)
        aC.hitMarkerOutline = bl
    end,
}
bk:Slider{
    Title = '击杀标记缩放',
    Value = {
        Min = 1,
        Max = 3,
        Default = 1.4,
    },
    Step = 0.1,
    Flag = 'hitMarkerKillScale',
    Callback = function(bl)
        aC.hitMarkerKillScale = bl
    end,
}
bk:Toggle{
    Title = '命中标记伤害',
    Value = false,
    Flag = 'hitMarkerDamage',
    Callback = function(bl)
        aC.hitMarkerDamage = bl
    end,
}
bk:Slider{
    Title = '世界标记上升',
    Value = {
        Min = 0,
        Max = 6,
        Default = 0,
    },
    Step = 0.5,
    Flag = 'hitMarkerRise',
    Callback = function(bl)
        aC.hitMarkerRise = bl
    end,
}
bk:Button{
    Title = '测试命中标记',
    Callback = function()
        if a_.testMarker then
            a_.testMarker()
        end
    end,
}
bk:Section{
    Title = '子弹轨迹',
}
bk:Toggle{
    Title = '子弹轨迹',
    Value = false,
    Flag = 'tracerEnabled',
    Callback = function(bl)
        aC.tracer = bl
    end,
}

aF = bk:Colorpicker{
    Title = '轨迹颜色',
    Default = aD,
    Flag = 'tracerColor',
    Callback = function(bl)
        aD = bl
    end,
}

bk:Slider{
    Title = '轨迹宽度',
    Value = {
        Min = 1,
        Max = 30,
        Default = 6,
    },
    Flag = 'tracerWidth',
    Callback = function(bl)
        aC.tracerWidth = bl / 100
    end,
}
bk:Slider{
    Title = '轨迹持续时间 (秒)',
    Value = {
        Min = 0.1,
        Max = 10,
        Default = 1,
    },
    Step = 0.1,
    Flag = 'tracerLife',
    Callback = function(bl)
        aC.tracerLife = bl
    end,
}
bk:Dropdown{
    Title = '轨迹样式',
    Values = {
        'Line',
        'Beam',
        'Lightning',
        'Laser',
    },
    Value = 'Line',
    Flag = 'tracerStyle',
    Callback = function(bl)
        aC.tracerStyle = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Dropdown{
    Title = '轨迹起点',
    Values = {
        'Gun',
        'Eye',
    },
    Value = 'Gun',
    Flag = 'tracerFrom',
    Callback = function(bl)
        aC.tracerFrom = type(bl) == 'table' and bl[1] or bl
    end,
}
bk:Toggle{
    Title = '彩虹轨迹',
    Value = false,
    Flag = 'tracerRainbow',
    Callback = function(bl)
        aC.tracerRainbow = bl
    end,
}
bk:Toggle{
    Title = '仅命中时显示',
    Value = false,
    Flag = 'tracerOnlyHits',
    Callback = function(bl)
        aC.tracerOnlyHits = bl
    end,
}
bk:Toggle{
    Title = '命中点标记',
    Value = false,
    Flag = 'impactEnabled',
    Callback = function(bl)
        aC.impact = bl
    end,
}
bk:Slider{
    Title = '命中点大小',
    Value = {
        Min = 0.1,
        Max = 1.5,
        Default = 0.35,
    },
    Step = 0.05,
    Flag = 'impactSize',
    Callback = function(bl)
        aC.impactSize = bl
    end,
}
bk:Toggle{
    Title = '命中点发光',
    Value = false,
    Flag = 'impactGlow',
    Callback = function(bl)
        aC.impactGlow = bl
    end,
}

aG = bk:Colorpicker{
    Title = '命中点颜色',
    Default = aE,
    Flag = 'impactColor',
    Callback = function(bl)
        aE = bl
    end,
}

do
-- 命中 / 击杀音效预设（名字 → Roblox 音频 ID）
local SoundPresets = {
    {'Fatality', '115982072912004'},
    {'Skeet', '83717596220569'},
    {'Bell', '83641156499511'},
    {'COD', '77082587278347'},
    {'Metal', '2868331684'},
    {'TF2 Critical', '6405267300'},
    {'TF2', '118731928809041'},
    {'Rust', '121566025787365'},
    {'Neverlose', '2866718318'},
    {'NL', '82938206376993'},
}

local SoundPresetMap = {}

for _, preset in ipairs(SoundPresets)do
    SoundPresetMap[preset[1]] = preset[2]
end

local function SoundPresetValues()
    local list = {}

    for _, preset in ipairs(SoundPresets)do
        list[#list + 1] = preset[1]
    end

    list[#list + 1] = '自定义'

    return list
end

local function SoundPresetName(id)
    local target = tostring(id or ''):match('%d+') or tostring(id or '')

    for _, preset in ipairs(SoundPresets)do
        if preset[2] == target then
            return preset[1]
        end
    end

    return '自定义'
end

local function SoundPresetId(name)
    return SoundPresetMap[name]
end

bk:Section{
    Title = '命中音效',
}
bk:Toggle{
    Title = '命中音效',
    Value = false,
    Flag = 'hitSound',
    Callback = function(bl)
        aC.hitSound = bl
    end,
}
local hitIdInput
local hitPresetSync = false
local hitPreset = bk:Dropdown{
    Title = '命中音效预设',
    Values = SoundPresetValues(),
    Value = SoundPresetName(aC.hitSoundId),
    Callback = function(bl)
        local id = SoundPresetId(bl)

        if id and not hitPresetSync then
            aC.hitSoundId = id

            if hitIdInput then
                hitPresetSync = true
                hitIdInput:Set(id)
                hitPresetSync = false
            end
        end
    end,
}

hitIdInput = bk:Input{
    Title = '命中音效 ID（自定义）',
    Value = aC.hitSoundId,
    Placeholder = '3744371342',
    Flag = 'hitSoundId',
    Callback = function(bl)
        aC.hitSoundId = bl

        if hitPreset and not hitPresetSync then
            hitPresetSync = true
            hitPreset:Set(SoundPresetName(bl))
            hitPresetSync = false
        end
    end,
}
bk:Slider{
    Title = '命中音量',
    Value = {
        Min = 0,
        Max = 100,
        Default = 60,
    },
    Flag = 'hitVol',
    Callback = function(bl)
        aC.hitVol = bl / 100
    end,
}
bk:Button{
    Title = '测试命中音效',
    Callback = function()
        zT(aC.hitSoundId, aC.hitVol)
    end,
}
bk:Section{
    Title = '击杀音效',
}
bk:Toggle{
    Title = '击杀音效',
    Value = false,
    Flag = 'killSound',
    Callback = function(bl)
        aC.killSound = bl
    end,
}
local killIdInput
local killPresetSync = false
local killPreset = bk:Dropdown{
    Title = '击杀音效预设',
    Values = SoundPresetValues(),
    Value = SoundPresetName(aC.killSoundId),
    Callback = function(bl)
        local id = SoundPresetId(bl)

        if id and not killPresetSync then
            aC.killSoundId = id

            if killIdInput then
                killPresetSync = true
                killIdInput:Set(id)
                killPresetSync = false
            end
        end
    end,
}

killIdInput = bk:Input{
    Title = '击杀音效 ID（自定义）',
    Value = aC.killSoundId,
    Placeholder = '3744371342',
    Flag = 'killSoundId',
    Callback = function(bl)
        aC.killSoundId = bl

        if killPreset and not killPresetSync then
            killPresetSync = true
            killPreset:Set(SoundPresetName(bl))
            killPresetSync = false
        end
    end,
}
bk:Slider{
    Title = '击杀音量',
    Value = {
        Min = 0,
        Max = 100,
        Default = 100,
    },
    Flag = 'killVol',
    Callback = function(bl)
        aC.killVol = bl / 100
    end,
}
bk:Button{
    Title = '测试击杀音效',
    Callback = function()
        zT(aC.killSoundId, aC.killVol)
    end,
}


end

local bl = ad:Tab{
    Title = '移动',
    Icon = 'move',
}

bl:Section{
    Title = '连跳',
}

do
    local bm = bl:Toggle{
        Title = '自动连跳',
        Value = false,
        Flag = 'bhop',
        Callback = function(bm)
            vT(bm)
        end,
    }

    ak.register('Auto Bhop', bm, {
        kind = 'toggle',
        title = '自动连跳',
        isActive = function()
            return aC.bhop
        end,
        setState = function(bn)
            vT(bn)
            pcall(function()
                bm:Set(bn)
            end)
        end,
    })
end

bl:Section{
    Title = '自动侧移',
}

do
    local bm = bl:Toggle{
        Title = '静默自动侧移',
        Value = false,
        Flag = 'strafe',
        Callback = function(bm)
            aC.strafe = bm
        end,
    }

    ak.register('Auto Strafe', bm, {
        kind = 'toggle',
        title = '自动侧移',
        isActive = function()
            return aC.strafe
        end,
        setState = function(bn)
            aC.strafe = bn

            pcall(function()
                bm:Set(bn)
            end)
        end,
    })
end

bl:Dropdown{
    Title = '侧移模式',
    Values = {
        'Rage',
        'Legit',
    },
    Value = 'Rage',
    Flag = 'strafeMode',
    Callback = function(bm)
        aC.strafeMode = type(bm) == 'table' and bm[1] or bm
    end,
}
bl:Toggle{
    Title = '快速转向',
    Value = true,
    Flag = 'strafeFastTurn',
    Callback = function(bm)
        aC.fastTurn = bm
    end,
}
bl:Slider{
    Title = '对齐阈值',
    Value = {
        Min = 1,
        Max = 30,
        Default = 6,
    },
    Flag = 'strafeAlign',
    Callback = function(bm)
        aC.alignDeg = bm
    end,
}

local bm, bn, bo, bp, bq, br, bs, bt, bu, bv = game:GetService'Lighting', {
    Galaxy = {
        Bk = 'rbxassetid://159454299',
        Dn = 'rbxassetid://159454296',
        Ft = 'rbxassetid://159454293',
        Lf = 'rbxassetid://159454286',
        Rt = 'rbxassetid://159454300',
        Up = 'rbxassetid://159454288',
    },
    ['Pink Sky'] = {
        Lf = 'rbxassetid://271042310',
        Bk = 'rbxassetid://271042516',
        Dn = 'rbxassetid://271077243',
        Ft = 'rbxassetid://271042556',
        Rt = 'rbxassetid://271042467',
        Up = 'rbxassetid://271077958',
    },
    Sunset = {
        Bk = 'rbxassetid://458016711',
        Dn = 'rbxassetid://458016826',
        Ft = 'rbxassetid://458016532',
        Lf = 'rbxassetid://458016655',
        Rt = 'rbxassetid://458016782',
        Up = 'rbxassetid://458016792',
    },
    Night = {
        Bk = 'rbxassetid://48020371',
        Dn = 'rbxassetid://48020144',
        Ft = 'rbxassetid://48020234',
        Lf = 'rbxassetid://48020211',
        Rt = 'rbxassetid://48020254',
        Up = 'rbxassetid://48020383',
    },
    Custom = {},
    Evening = {
        Lf = 'rbxassetid://7950573918',
        Bk = 'rbxassetid://7950569153',
        Dn = 'rbxassetid://7950570785',
        Ft = 'rbxassetid://7950572449',
        Rt = 'rbxassetid://7950575055',
        Up = 'rbxassetid://7950627627',
    },
}, false, Color3.fromRGB(75, 58, 222), Color3.fromRGB(109, 58, 206), false, 12, 0, false, 'Galaxy'
local bw, bx, by, bz = bm.Ambient, bm.OutdoorAmbient, bm.ClockTime, Instance.new'ColorCorrectionEffect'

bz.Name = 'ZamlbloxSaturation'
bz.Enabled = false
bz.Parent = bm

aa.onUnload((function(bA)
    return function()
        if bo then
            bm.Ambient = bw
            bm.OutdoorAmbient = bx
        end
        if br then
            pcall(function()
                bm.ClockTime = by
            end)
        end

        pcall(function()
            bm.GlobalShadows = bA
        end)
        pcall(function()
            bz:Destroy()
        end)

        local bB = bm:FindFirstChild'ZamlbloxSky'

        if bB then
            bB:Destroy()
        end
    end
end)(bm.GlobalShadows))

local function BU()
    local bA = bm:FindFirstChild'ZamlbloxSky'

    if bu then
        local bB = bn[bv]

        if not (bB and bB.Bk) then
            return
        end

        local bC = bA or Instance.new'Sky'

        bC.Name = 'ZamlbloxSky'
        bC.SkyboxBk, bC.SkyboxDn, bC.SkyboxFt = bB.Bk, bB.Dn, bB.Ft
        bC.SkyboxLf, bC.SkyboxRt, bC.SkyboxUp = bB.Lf, bB.Rt, bB.Up
        bC.Parent = bm
    elseif bA then
        bA:Destroy()
    end
end

aa.connect(O.Heartbeat, function()
    if bo then
        bm.Ambient = bp
        bm.OutdoorAmbient = bq
    end
    if br then
        bm.ClockTime = bs
    end
end)

local bA = ad:Tab{
    Title = '世界',
    Icon = 'globe',
}

bA:Section{
    Title = '光照',
}
bA:Toggle{
    Title = '环境光',
    Value = false,
    Flag = 'wrl_ambient',
    Callback = function(bB)
        bo = bB

        if not bB then
            bm.Ambient = bw
            bm.OutdoorAmbient = bx
        end
    end,
}

local bB, bC = bA:Colorpicker{
    Title = '环境光颜色',
    Default = bp,
    Flag = 'wrl_ambientColor',
    Callback = function(bB)
        bp = bB
    end,
}, bA:Colorpicker{
    Title = '室外光颜色',
    Default = bq,
    Flag = 'wrl_outdoorColor',
    Callback = function(bB)
        bq = bB
    end,
}

bA:Toggle{
    Title = '阴影贴图',
    Value = bm.GlobalShadows,
    Flag = 'wrl_shadows',
    Callback = function(bD)
        pcall(function()
            bm.GlobalShadows = bD
        end)
    end,
}
bA:Toggle{
    Title = '强制时间',
    Value = false,
    Flag = 'wrl_forcetime',
    Callback = function(bD)
        br = bD

        if not bD then
            pcall(function()
                bm.ClockTime = by
            end)
        end
    end,
}
bA:Slider{
    Title = '时间',
    Value = {
        Min = 0,
        Max = 24,
        Default = 12,
    },
    Step = 1,
    Flag = 'wrl_time',
    Callback = function(bD)
        bs = bD
    end,
}
bA:Section{
    Title = '效果',
}
bA:Toggle{
    Title = '饱和度',
    Value = false,
    Flag = 'wrl_saturation',
    Callback = function(bD)
        bz.Enabled = bD
    end,
}
bA:Slider{
    Title = '饱和度数值',
    Value = {
        Min = -1,
        Max = 5,
        Default = 0,
    },
    Step = 0.05,
    Flag = 'wrl_satvalue',
    Callback = function(bD)
        bt = bD
        bz.Saturation = bD
    end,
}
bA:Section{
    Title = '天空盒',
}
bA:Toggle{
    Title = '天空盒',
    Value = false,
    Flag = 'wrl_skybox',
    Callback = function(bD)
        bu = bD

        BU()
    end,
}
bA:Dropdown{
    Title = '天空盒类型',
    Values = {
        'Galaxy',
        'Pink Sky',
        'Sunset',
        'Night',
        'Evening',
        'Custom',
    },
    Value = 'Galaxy',
    Flag = 'wrl_skyboxtype',
    Callback = function(bD)
        bv = type(bD) == 'table' and bD[1] or bD

        BU()
    end,
}
bA:Input{
    Title = '自定义天空盒 ID',
    Value = '',
    Placeholder = '资源 ID',
    Flag = 'wrl_skyboxid',
    Callback = function(bD)
        local bE, bF = AT(bD), bn.Custom

        bF.Bk, bF.Dn, bF.Ft, bF.Lf, bF.Rt, bF.Up = bE, bE, bE, bE, bE, bE

        BU()
    end,
}

do
    local bD, bE, bF, bG = {
        fullbright = false,
        bright = false,
        brightness = 2,
        exposure = 0,
        fog = 'Default',
        fogColor = Color3.fromRGB(190, 200, 220),
        fogStart = 0,
        fogEnd = 400,
        noPost = false,
        night = false,
        nightStrength = 0.6,
        asus = false,
        asusValue = 0.5,
        tint = false,
        tintColor = Color3.fromRGB(110, 90, 255),
        tintStrength = 0.5,
        weather = 'Off',
        weatherAmount = 1,
    }, {
        Brightness = bm.Brightness,
        Exposure = bm.ExposureCompensation,
        FogColor = bm.FogColor,
        FogStart = bm.FogStart,
        FogEnd = bm.FogEnd,
    }, Color3.new(1, 1, 1), Instance.new'ColorCorrectionEffect'

    bG.Name = 'ZamlbloxGrade'
    bG.Enabled = false
    bG.Parent = bm

    local bH = Instance.new'ColorCorrectionEffect'

    bH.Name = 'ZamlbloxNight'
    bH.Enabled = false
    bH.Parent = bm

    local bI = Instance.new'BloomEffect'

    bI.Name = 'ZamlbloxBloom'
    bI.Enabled = false
    bI.Parent = bm

    local bJ = {}

    local function y(bK)
        bD.fog = bK

        if bK == 'Default' then
            for bL, bM in ipairs(bJ)do
                pcall(function()
                    bM.Parent = bm
                end)
            end

            bJ = {}
            bm.FogColor, bm.FogStart, bm.FogEnd = bE.FogColor, bE.FogStart, bE.FogEnd
        else
            for bL, bM in ipairs(bm:GetChildren())do
                if bM:IsA'Atmosphere' then
                    bJ[#bJ + 1] = bM
                    bM.Parent = nil
                end
            end
        end
    end

    local bK = {}

    local function q()
        for bL, bM in ipairs{bm, at}do
            for bN, bO in ipairs(bM:GetChildren())do
                if bO:IsA'PostEffect' and bO.Name:sub(1, 8) ~= 'Zamlblox' then
                    if bK[bO] == nil then
                        bK[bO] = bO.Enabled
                    end
                    if bO.Enabled then
                        bO.Enabled = false
                    end
                end
            end
        end
    end
    local function v()
        for bL, bM in pairs(bK)do
            pcall(function()
                bL.Enabled = bM
            end)
        end

        bK = {}
    end

    local bL, bM, bN = {}, 0, false

    local function C()
        return bD.asus or bD.tint
    end
    local function Q()
        bM = bM + 1

        local bO = bM

        task.spawn(function()
            local bP = {[at] = true}

            for bQ, bR in ipairs{
                'Characters',
                'Debris',
            }do
                local bS = workspace:FindFirstChild(bR)

                if bS then
                    bP[bS] = true
                end
            end

            local bQ = 0

            local function z(bR)
                if not bR:IsA'BasePart' or bR:IsA'Terrain' then
                    return
                end

                local bS = bL[bR]

                if not bS then
                    if not C() then
                        return
                    end

                    bS = {
                        bR.Transparency,
                        bR.Color,
                    }
                    bL[bR] = bS
                end

                bR.Transparency = (bD.asus and bS[1] < 1) and math.max(bS[1], bD.asusValue) or bS[1]
                bR.Color = bD.tint and bS[2]:Lerp(bD.tintColor, bD.tintStrength) or bS[2]
            end

            for bR, bS in ipairs(workspace:GetChildren())do
                if not bP[bS] and not u:GetPlayerFromCharacter(bS) then
                    pcall(z, bS)

                    for bU, bV in ipairs(bS:GetDescendants())do
                        if bO ~= bM then
                            return
                        end

                        pcall(z, bV)

                        bQ = bQ + 1

                        if bQ % 2500 == 0 then
                            task.wait()
                        end
                    end
                end
            end

            if not C() then
                bL = {}
            end
        end)
    end
    local function b()
        if bN then
            return
        end

        bN = true

        task.delay(0.3, function()
            bN = false

            if not aa.unloaded then
                Q()
            end
        end)
    end

    local bO = Instance.new'Part'

    bO.Name = 'ZamlbloxWeather'
    bO.Anchored, bO.CanCollide, bO.CanQuery, bO.CanTouch, bO.CastShadow = true, false, false, false, false
    bO.Transparency = 1
    bO.Size = Vector3.new(140, 1, 140)
    bO.Parent = aS

    local bP = Instance.new'ParticleEmitter'

    bP.EmissionDirection = Enum.NormalId.Bottom
    bP.Enabled = false
    bP.Parent = bO

    local function w()
        local bQ, bR = bD.weather, bD.weatherAmount

        bP.Enabled = bQ ~= 'Off'

        if bQ == 'Snow' then
            bP.Rate = 350 * bR
            bP.Lifetime = NumberRange.new(7, 9)
            bP.Speed = NumberRange.new(8, 12)
            bP.SpreadAngle = Vector2.new(12, 12)
            bP.Acceleration = Vector3.new(1.5, 0, 0.5)
            bP.Size = NumberSequence.new(0.22)
            bP.Transparency = NumberSequence.new(0.15)
            bP.Color = ColorSequence.new(bF)
            bP.LightEmission = 0.6
            bP.RotSpeed = NumberRange.new(-60, 60)

            pcall(function()
                bP.Orientation = Enum.ParticleOrientation.FacingCamera
            end)
            pcall(function()
                bP.Squash = NumberSequence.new(0)
            end)
        elseif bQ == 'Rain' then
            bP.Rate = 1400 * bR
            bP.Lifetime = NumberRange.new(0.8, 1)
            bP.Speed = NumberRange.new(85, 95)
            bP.SpreadAngle = Vector2.new(2, 2)
            bP.Acceleration = Vector3.new(0, 0, 0)
            bP.Size = NumberSequence.new(0.14)
            bP.Transparency = NumberSequence.new(0.45)
            bP.Color = ColorSequence.new(Color3.fromRGB(170, 195, 255))
            bP.LightEmission = 0.3
            bP.RotSpeed = NumberRange.new(0)

            pcall(function()
                bP.Orientation = Enum.ParticleOrientation.VelocityParallel
            end)
            pcall(function()
                bP.Squash = NumberSequence.new(6)
            end)
        end
    end

    local bQ, bR = 0, workspace:GetAttribute'Map'

    aa.connect(O.RenderStepped, function()
        if bD.fullbright then
            bm.Ambient, bm.OutdoorAmbient = bF, bF
            bm.Brightness = 2
        elseif bD.bright then
            bm.Brightness = bD.brightness
        end
        if bD.bright then
            bm.ExposureCompensation = bD.exposure
        end
        if bD.fog == 'None' then
            bm.FogStart, bm.FogEnd = 1000000, 1000000
        elseif bD.fog == 'Custom' then
            bm.FogColor, bm.FogStart, bm.FogEnd = bD.fogColor, bD.fogStart, math.max(bD.fogEnd, bD.fogStart + 1)
        end
        if bD.weather ~= 'Off' then
            bO.CFrame = CFrame.new(at.CFrame.Position + Vector3.new(0, bD.weather == 'Rain' and 45 or 35, 0))
        end

        local bS = os.clock()

        if bS - bQ > 0.5 then
            bQ = bS

            if bD.noPost then
                q()
            end
            if bD.fog ~= 'Default' and bm:FindFirstChildOfClass'Atmosphere' then
                y(bD.fog)
            end

            local bU = workspace:GetAttribute'Map'

            if bU ~= bR then
                bR = bU
                bL = {}

                if C() then
                    task.delay(3, function()
                        if not aa.unloaded then
                            Q()
                        end
                    end)
                end
            end
        end
    end)

    local function o()
        if not bD.fullbright and not bD.bright then
            bm.Brightness = bE.Brightness
        end
        if not bD.fullbright and not bo then
            bm.Ambient, bm.OutdoorAmbient = bw, bx
        end
        if not bD.bright then
            bm.ExposureCompensation = bE.Exposure
        end
    end

    aa.onUnload(function()
        bD.fullbright, bD.bright, bD.noPost, bD.asus, bD.tint = false, false, false, false, false

        pcall(o)
        pcall(y, 'Default')
        pcall(v)

        bM = bM + 1

        for bS, bU in pairs(bL)do
            pcall(function()
                bS.Transparency, bS.Color = bU[1], bU[2]
            end)
        end

        bG:Destroy()
        bH:Destroy()
        bI:Destroy()
    end)

    local function n()
        local bS = bD.nightStrength

        bH.Enabled = bD.night
        bH.Brightness = -0.28 * bS
        bH.Contrast = 0.2 * bS
        bH.Saturation = -0.15 * bS
        bH.TintColor = bF:Lerp(Color3.fromRGB(140, 155, 255), bS)
    end

    bA:Section{
        Title = '亮度',
    }
    bA:Toggle{
        Title = '全亮',
        Value = false,
        Flag = 'wrl_fullbright',
        Callback = function(bS)
            bD.fullbright = bS

            if not bS then
                o()
            end
        end,
    }
    bA:Toggle{
        Title = '自定义亮度',
        Value = false,
        Flag = 'wrl_bright',
        Callback = function(bS)
            bD.bright = bS

            if not bS then
                o()
            end
        end,
    }
    bA:Slider{
        Title = '太阳亮度',
        Value = {
            Min = 0,
            Max = 10,
            Default = 2,
        },
        Step = 0.1,
        Flag = 'wrl_brightness',
        Callback = function(bS)
            bD.brightness = bS
        end,
    }
    bA:Slider{
        Title = '曝光',
        Value = {
            Min = -3,
            Max = 3,
            Default = 0,
        },
        Step = 0.05,
        Flag = 'wrl_exposure',
        Callback = function(bS)
            bD.exposure = bS
        end,
    }
    bA:Toggle{
        Title = '夜间模式',
        Value = false,
        Flag = 'wrl_night',
        Callback = function(bS)
            bD.night = bS

            n()
        end,
    }
    bA:Slider{
        Title = '夜间强度',
        Value = {
            Min = 0.1,
            Max = 1,
            Default = 0.6,
        },
        Step = 0.05,
        Flag = 'wrl_nightStrength',
        Callback = function(bS)
            bD.nightStrength = bS

            n()
        end,
    }
    bA:Section{
        Title = '雾',
    }
    bA:Dropdown{
        Title = '雾',
        Values = {
            'Default',
            'None',
            'Custom',
        },
        Value = 'Default',
        Flag = 'wrl_fog',
        Callback = function(bS)
            y(type(bS) == 'table' and bS[1] or bS)
        end,
    }
    bA:Colorpicker{
        Title = '雾颜色',
        Default = bD.fogColor,
        Flag = 'wrl_fogColor',
        Callback = function(bS)
            bD.fogColor = bS
        end,
    }
    bA:Slider{
        Title = '雾开始',
        Value = {
            Min = 0,
            Max = 1000,
            Default = 0,
        },
        Step = 10,
        Flag = 'wrl_fogStart',
        Callback = function(bS)
            bD.fogStart = bS
        end,
    }
    bA:Slider{
        Title = '雾结束',
        Value = {
            Min = 20,
            Max = 3000,
            Default = 400,
        },
        Step = 10,
        Flag = 'wrl_fogEnd',
        Callback = function(bS)
            bD.fogEnd = bS
        end,
    }
    bA:Section{
        Title = '后处理',
    }
    bA:Toggle{
        Title = '移除游戏特效',
        Value = false,
        Flag = 'wrl_noPost',
        Callback = function(bS)
            bD.noPost = bS

            if bS then
                q()
            else
                v()
            end
        end,
    }
    bA:Toggle{
        Title = '色彩分级',
        Value = false,
        Flag = 'wrl_grade',
        Callback = function(bS)
            bG.Enabled = bS
        end,
    }
    bA:Slider{
        Title = '对比度',
        Value = {
            Min = -1,
            Max = 2,
            Default = 0,
        },
        Step = 0.05,
        Flag = 'wrl_contrast',
        Callback = function(bS)
            bG.Contrast = bS
        end,
    }
    bA:Slider{
        Title = '分级亮度',
        Value = {
            Min = -1,
            Max = 1,
            Default = 0,
        },
        Step = 0.05,
        Flag = 'wrl_gradeBright',
        Callback = function(bS)
            bG.Brightness = bS
        end,
    }
    bA:Colorpicker{
        Title = '屏幕色调',
        Default = bF,
        Flag = 'wrl_gradeTint',
        Callback = function(bS)
            bG.TintColor = bS
        end,
    }
    bA:Toggle{
        Title = '泛光',
        Value = false,
        Flag = 'wrl_bloom',
        Callback = function(bS)
            bI.Enabled = bS
        end,
    }
    bA:Slider{
        Title = '泛光强度',
        Value = {
            Min = 0,
            Max = 5,
            Default = 1,
        },
        Step = 0.05,
        Flag = 'wrl_bloomIntensity',
        Callback = function(bS)
            bI.Intensity = bS
        end,
    }
    bA:Slider{
        Title = '泛光大小',
        Value = {
            Min = 0,
            Max = 56,
            Default = 24,
        },
        Flag = 'wrl_bloomSize',
        Callback = function(bS)
            bI.Size = bS
        end,
    }
    bA:Slider{
        Title = '泛光阈值',
        Value = {
            Min = 0,
            Max = 4,
            Default = 2,
        },
        Step = 0.05,
        Flag = 'wrl_bloomThreshold',
        Callback = function(bS)
            bI.Threshold = bS
        end,
    }
    bA:Section{
        Title = '地图',
    }
    bA:Toggle{
        Title = '墙体透视',
        Value = false,
        Flag = 'wrl_asus',
        Callback = function(bS)
            bD.asus = bS

            Q()
        end,
    }
    bA:Slider{
        Title = '墙体透明度',
        Value = {
            Min = 10,
            Max = 95,
            Default = 50,
        },
        Step = 5,
        Flag = 'wrl_asusValue',
        Callback = function(bS)
            bD.asusValue = bS / 100

            if bD.asus then
                b()
            end
        end,
    }
    bA:Toggle{
        Title = '地图色调',
        Value = false,
        Flag = 'wrl_tint',
        Callback = function(bS)
            bD.tint = bS

            Q()
        end,
    }
    bA:Colorpicker{
        Title = '色调颜色',
        Default = bD.tintColor,
        Flag = 'wrl_tintColor',
        Callback = function(bS)
            bD.tintColor = bS

            if bD.tint then
                b()
            end
        end,
    }
    bA:Slider{
        Title = '色调强度',
        Value = {
            Min = 5,
            Max = 100,
            Default = 50,
        },
        Step = 5,
        Flag = 'wrl_tintStrength',
        Callback = function(bS)
            bD.tintStrength = bS / 100

            if bD.tint then
                b()
            end
        end,
    }
    bA:Section{
        Title = '天气',
    }
    bA:Dropdown{
        Title = '天气',
        Values = {
            'Off',
            'Snow',
            'Rain',
        },
        Value = 'Off',
        Flag = 'wrl_weather',
        Callback = function(bS)
            bD.weather = type(bS) == 'table' and bS[1] or bS

            w()
        end,
    }
    bA:Slider{
        Title = '天气数量',
        Value = {
            Min = 0.2,
            Max = 3,
            Default = 1,
        },
        Step = 0.1,
        Flag = 'wrl_weatherAmount',
        Callback = function(bS)
            bD.weatherAmount = bS

            w()
        end,
    }
end
do
    local bD, bE, bF = {
        drops = false,
        dropColor = Color3.fromRGB(235, 235, 240),
        dropDist = 150,
        bomb = false,
        shotChams = false,
        shotColor = Color3.fromRGB(120, 190, 255),
        shotLife = 2,
        sun = false,
        sunLatitude = 40,
        lightColor = Color3.fromRGB(255, 170, 110),
        noCelestial = false,
        noStars = false,
        noClouds = false,
    }, Color3.fromRGB(255, 86, 110), Instance.new'Folder'

    bF.Name = 'WorldItems'
    bF.Parent = aS

    local bG, bH, bI = {}, nil, nil

    local function l(bJ)
        local bK = bJ:IsA'Model' and bJ.PrimaryPart or bJ:IsA'BasePart' and bJ or bJ:FindFirstChildWhichIsA('BasePart', true)

        if not bK then
            return nil
        end

        local bL = Instance.new'BillboardGui'

        bL.Size = UDim2.fromOffset(160, 30)
        bL.AlwaysOnTop = true
        bL.StudsOffset = Vector3.new(0, 1, 0)
        bL.Adornee = bK
        bL.Parent = bF

        local bM = Instance.new'TextLabel'

        bM.Size = UDim2.fromScale(1, 1)
        bM.BackgroundTransparency = 1
        bM.Font = Enum.Font.GothamBold
        bM.TextSize = 12
        bM.TextStrokeTransparency = 0.4
        bM.Parent = bL

        local bN = {
            gui = bL,
            label = bM,
            part = bK,
        }

        bG[bJ] = bN

        return bN
    end
    local function r(bJ)
        local bK = bG[bJ]

        if bK then
            bK.gui:Destroy()

            bG[bJ] = nil
        end
    end

    local bJ = Instance.new'Frame'

    bJ.AnchorPoint = Vector2.new(0.5, 0)
    bJ.Position = UDim2.new(0.5, 0, 0, 150)
    bJ.Size = UDim2.fromOffset(240, 26)
    bJ.BackgroundColor3 = Color3.fromRGB(13, 13, 17)
    bJ.BackgroundTransparency = 0.1
    bJ.BorderSizePixel = 0
    bJ.Visible = false
    bJ.Parent = aL;
    (Instance.new('UICorner', bJ)).CornerRadius = UDim.new(0, 4)

    local bK = Instance.new'Frame'

    bK.Position = UDim2.new(0, 0, 1, -2)
    bK.Size = UDim2.new(1, 0, 0, 2)
    bK.BorderSizePixel = 0
    bK.Parent = bJ

    local bL = Instance.new'TextLabel'

    bL.Size = UDim2.new(1, 0, 1, -2)
    bL.BackgroundTransparency = 1
    bL.Font = Enum.Font.GothamBold
    bL.TextSize = 13
    bL.TextColor3 = Color3.fromRGB(235, 235, 240)
    bL.Parent = bJ

    local bM = 0

    aa.connect(O.RenderStepped, function()
        local bN = os.clock()

        if not (bD.drops or bD.bomb) then
            if next(bG) then
                for bO in pairs(bG)do
                    r(bO)
                end
            end

            bJ.Visible = false
            bH = nil

            return
        end
        if bN - bM > 0.25 then
            bM = bN

            local bO, bP = workspace:FindFirstChild'Debris', {}

            bH = nil

            if bO then
                for bQ, bR in ipairs(bO:GetChildren())do
                    if bR:IsA'Model' then
                        local bS = bR:GetAttribute'BombPlanted'

                        if type(bS) == 'string' then
                            if bD.bomb then
                                bH = bR

                                local bU, bV = pcall(ar.JSONDecode, ar, bS)

                                bI = bU and (type(bV) == 'table' and bV) or {}
                                bP[bR] = true
                            end
                        elseif bD.drops and type(bR:GetAttribute'Weapon') == 'string' then
                            bP[bR] = true
                        end
                    end
                end
            end
            if bD.bomb and not bH then
                for bQ, bR in ipairs((game:GetService'CollectionService'):GetTagged'Bomb')do
                    local bS = bR:GetAttribute'BombPlanted'

                    if type(bS) == 'string' and bR:IsDescendantOf(workspace) then
                        bH = bR

                        local bU, bV = pcall(ar.JSONDecode, ar, bS)

                        bI = bU and (type(bV) == 'table' and bV) or {}
                        bP[bR] = true

                        break
                    end
                end
            end

            for bQ in pairs(bG)do
                if not bP[bQ] or not bQ.Parent then
                    r(bQ)
                end
            end
            for bQ in pairs(bP)do
                if not bG[bQ] then
                    l(bQ)
                end
            end
        end

        local bO = (U()).Position

        for bP, bQ in pairs(bG)do
            if bP ~= bH and bQ.part.Parent then
                local bR, bS = (bQ.part.Position - bO).Magnitude, bP:GetAttribute'Weapon'
                local bU = bS == 'C4'

                bQ.gui.Enabled = bU or bR <= bD.dropDist
                bQ.label.TextColor3 = bU and bE or bD.dropColor
                bQ.label.Text = tostring(bS) .. ('  ' .. (math.floor(bR * 0.28) .. 'm'))
            end
        end

        local bP = false

        if bH and (bH.Parent and bG[bH]) then
            local bQ, bR, bS = bG[bH], math.max(tonumber(bI.TimeUntilExplode) or 40, 0.1), tonumber(bI.Time) or workspace:GetServerTimeNow()
            local bU, bV, bW = math.max((bS + bR) - workspace:GetServerTimeNow(), 0), bH:GetAttribute'Defused' == true, bH:GetAttribute'Exploded' == true or bH:GetAttribute'Exploding' == true
            local bX = bV and '已拆除' or bW and '已爆炸' or ('%.1f 秒'):format(bU)

            bQ.gui.Enabled = true
            bQ.label.TextColor3 = bE
            bQ.label.Text = 'C4  ' .. (bX .. ('  ' .. (math.floor((bQ.part.Position - bO).Magnitude * 0.28) .. 'm')))
            bP = true

            local bY, bZ = bV and 1 or math.clamp(bU / bR, 0, 1), type(bI.Site) == 'string' and ' ' .. bI.Site or ''

            bL.Text = '炸弹' .. (bZ .. ('  ' .. bX))
            bK.Size = UDim2.new(bY, 0, 0, 2)
            bK.BackgroundColor3 = bV and Color3.fromRGB(110, 230, 140) or (Color3.fromRGB(255, 70, 90)):Lerp(Color3.fromRGB(110, 230, 140), bY)
        end

        bJ.Visible = bP
    end)

    local bN, bO = {
        'Head',
        'UpperTorso',
        'LowerTorso',
        'LeftUpperArm',
        'LeftLowerArm',
        'LeftHand',
        'RightUpperArm',
        'RightLowerArm',
        'RightHand',
        'LeftUpperLeg',
        'LeftLowerLeg',
        'LeftFoot',
        'RightUpperLeg',
        'RightLowerLeg',
        'RightFoot',
    }, a_.onConfirm

    function a_.onConfirm(bP, bQ, bR, bS, bU)
        if bO then
            pcall(bO, bP, bQ, bR, bS, bU)
        end
        if not bD.shotChams or not bS then
            return
        end

        local bV = Instance.new'Model'

        bV.Name = 'ShotCham'

        local bW = 0

        for bX, bY in ipairs(bN)do
            local bZ = bS:FindFirstChild(bY)

            if bZ and bZ:IsA'BasePart' then
                local b_ = Instance.new'Part'

                b_.Anchored, b_.CanCollide, b_.CanQuery, b_.CanTouch, b_.CastShadow = true, false, false, false, false
                b_.Material = Enum.Material.Neon
                b_.Color = bD.shotColor
                b_.Transparency = 0.75
                b_.Size = bZ.Size
                b_.CFrame = bZ.CFrame
                b_.Parent = bV
                bW = bW + 1
            end
        end

        if bW == 0 then
            bV:Destroy()

            return
        end

        local bX = Instance.new'Highlight'

        bX.FillColor, bX.OutlineColor = bD.shotColor, bD.shotColor
        bX.FillTransparency = 0.6
        bX.OutlineTransparency = 0
        bX.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
        bX.Parent = bV
        bV.Parent = bF

        local bY = TweenInfo.new(bD.shotLife, Enum.EasingStyle.Quad, Enum.EasingDirection.In);

        (ap:Create(bX, bY, {
            FillTransparency = 1,
            OutlineTransparency = 1,
        })):Play()

        for bZ, b_ in ipairs(bV:GetChildren())do
            if b_:IsA'BasePart' then
                (ap:Create(b_, bY, {Transparency = 1})):Play()
            end
        end

        as:AddItem(bV, bD.shotLife + 0.1)
    end

    local bP = game:GetService'Lighting'
    local bQ, bR, bS, bU = {
        latitude = bP.GeographicLatitude,
        top = bP.ColorShift_Top,
    }, {}, nil, {}

    local function w()
        for bV, bW in ipairs(bP:GetChildren())do
            if bW:IsA'Sky' then
                if not bR[bW] then
                    bR[bW] = {
                        bW.CelestialBodiesShown,
                        bW.StarCount,
                        bW.SunAngularSize,
                        bW.MoonAngularSize,
                    }
                end

                local bX = bR[bW]

                bW.CelestialBodiesShown = not bD.noCelestial and bX[1]
                bW.SunAngularSize = bD.noCelestial and 0 or bX[3]
                bW.MoonAngularSize = bD.noCelestial and 0 or bX[4]
                bW.StarCount = bD.noStars and 0 or bX[2]
            elseif bW:IsA'SunRaysEffect' then
                if bU[bW] == nil then
                    bU[bW] = bW.Enabled
                end

                bW.Enabled = not bD.noCelestial and bU[bW]
            end
        end
        for bV, bW in ipairs(at:GetChildren())do
            if bW:IsA'SunRaysEffect' then
                if bU[bW] == nil then
                    bU[bW] = bW.Enabled
                end

                bW.Enabled = not bD.noCelestial and bU[bW]
            end
        end

        local bV = workspace.Terrain:FindFirstChildOfClass'Clouds'

        if bV then
            if bS == nil then
                bS = bV.Enabled
            end

            bV.Enabled = not bD.noClouds and bS
        end
    end

    local bV = 0

    aa.connect(O.Heartbeat, function()
        if bD.sun then
            bP.GeographicLatitude = bD.sunLatitude
            bP.ColorShift_Top = bD.lightColor
        end
        if (bD.noCelestial or bD.noStars or bD.noClouds) and os.clock() - bV > 0.5 then
            bV = os.clock()

            pcall(w)
        end
    end)
    aa.connect(bP.ChildAdded, function(bW)
        if (bD.noCelestial or bD.noStars) and (bW:IsA'Sky' or bW:IsA'SunRaysEffect') then
            task.defer(function()
                pcall(w)
            end)
        end
    end)

    local function n()
        bP.GeographicLatitude = bQ.latitude
        bP.ColorShift_Top = bQ.top
    end

    aa.onUnload(function()
        pcall(n)

        bD.noCelestial, bD.noStars, bD.noClouds = false, false, false

        pcall(w)
        pcall(function()
            bJ:Destroy()
        end)
        pcall(function()
            bF:Destroy()
        end)

        a_.onConfirm = bO
    end)
    bA:Section{
        Title = '物品',
    }
    bA:Toggle{
        Title = '掉落武器',
        Value = false,
        Flag = 'wrl_drops',
        Callback = function(bW)
            bD.drops = bW
        end,
    }
    bA:Colorpicker{
        Title = '掉落武器颜色',
        Default = bD.dropColor,
        Flag = 'wrl_dropColor',
        Callback = function(bW)
            bD.dropColor = bW
        end,
    }
    bA:Slider{
        Title = '掉落武器距离',
        Value = {
            Min = 20,
            Max = 600,
            Default = 150,
        },
        Step = 10,
        Flag = 'wrl_dropDist',
        Callback = function(bW)
            bD.dropDist = bW
        end,
    }
    bA:Toggle{
        Title = '炸弹计时器',
        Value = false,
        Flag = 'wrl_bomb',
        Callback = function(bW)
            bD.bomb = bW
        end,
    }
end

local bD, bE, bF = {}, 'zaml/bloxstrike/skins.json', {}

local function UU()
    pcall(function()
        if isfolder and (makefolder and not isfolder'zaml/bloxstrike') then
            if not isfolder'zaml' then
                makefolder'zaml'
            end

            makefolder'zaml/bloxstrike'
        end

        writefile(bE, ar:JSONEncode{
            skins = bD,
            knife = aC.knife,
            knifeSkin = aC.knifeSkin,
        })
    end)
end

pcall(function()
    if isfile and isfile(bE) then
        local bG = ar:JSONDecode(readfile(bE))

        if type(bG) == 'table' then
            bD = type(bG.skins) == 'table' and bG.skins or {}
            aC.knife, aC.knifeSkin = bG.knife, bG.knifeSkin
        end
    end
end)

local bG, bH = {
    'Rifle',
    'Pistol',
    'SMG',
    'Heavy',
    'Knife',
}, {
    Rifle = {},
    Pistol = {},
    SMG = {},
    Heavy = {},
    Knife = {},
}

do
    local bI = {}

    for bJ, bK in ipairs(aB:GetChildren())do
        if not bI[bK.Name] then
            bI[bK.Name] = true

            local bL, bM = pcall(require, bK)

            if bL and type(bM) == 'table' then
                local bN

                if bM.Class == 'Melee' then
                    bN = 'Knife'
                    bF[bK.Name] = true
                elseif bM.Class == 'Weapon' and bH[bM.Type] ~= nil then
                    bN = bM.Type
                end
                if bN then
                    local bO, bP = pcall(az.GetAllSkinsForWeapon, bK.Name)

                    if bO and type(bP) == 'table' then
                        for bQ, bR in pairs(bP)do
                            if type(bR) == 'table' and (bR.skin and (bR.skin ~= 'Stock' and bR.isEnabled ~= false)) then
                                local bS = bR.wearImages and (bR.wearImages[1] and bR.wearImages[1].assetId)

                                table.insert(bH[bN], {
                                    weapon = bK.Name,
                                    skin = bR.skin,
                                    rarity = bR.rarity,
                                    image = bS or '',
                                })
                            end
                        end
                    end
                end
            end
        end
    end
    for bJ, bK in pairs(bH)do
        table.sort(bK, function(bL, bM)
            if bL.weapon ~= bM.weapon then
                return bL.weapon < bM.weapon
            end

            return bL.skin < bM.skin
        end)
    end
end
do
    local bI

    bI = Q(aA.new, function(bJ, bK, bL, bM)
        if aa.unloaded or not aC.skins then
            return bI(bJ, bK, bL, bM)
        end
        if aC.knife and (aC.knifeSkin and bF[bK]) then
            if bK ~= aC.knife then
                bJ.ViewmodelCameraWeapon = nil
            end

            return bI(bJ, aC.knife, aC.knifeSkin, bM)
        end

        return bI(bJ, bK, bD[bK] or bL, bM)
    end)

    pcall(function()
        local bJ = require(L.Database.Components.Common.AttachGlovesToViewmodel)

        if type(bJ) ~= 'function' or type(az.GetGloves) ~= 'function' then
            return
        end

        local bK

        bK = Q(bJ, function(bL, bM, ...)
            if not aa.unloaded and (aC.skins and (aC.glove and aC.gloveSkin)) then
                local bN, bO = pcall(az.GetGloves, aC.glove, aC.gloveSkin, aC.float)

                if bN and typeof(bO) == 'Instance' then
                    local bP = bO:GetChildren()

                    if #bP > 0 then
                        return bK(bP, bM, ...)
                    end
                end
            end

            return bK(bL, bM, ...)
        end)
    end)

    local bJ

    bJ = Q(az.GetCameraModel, function(bK, bL, bM, bN, ...)
        if aa.unloaded or not aC.skins then
            return bJ(bK, bL, bM, bN, ...)
        end

        local bO = aC.statTrak and aC.statTrakCount or nil
        local bP, bQ = pcall(bJ, bK, bL, aC.float, bO, ...)

        if bP and bQ then
            return bQ
        end

        return bJ(bK, bL, bM, bN, ...)
    end)

    pcall(function()
        local bK

        bK = Q(aA.claim, function(...)
            if not aa.unloaded and aC.skins then
                return nil
            end

            return bK(...)
        end)
    end)
end

local bI

do
    local bJ = false

    local function E()
        bJ = false

        if aa.unloaded then
            return
        end

        local bK = _.Character

        if not bK then
            return
        end

        local bL, bM = pcall(filtergc, 'table', {
            Keys = {
                'Viewmodel',
                'Skin',
                'Slot',
            },
        }, false)

        if not bL or type(bM) ~= 'table' then
            return
        end
        if setthreadidentity then
            pcall(setthreadidentity, 2)
        end

        for bN, bO in ipairs(bM)do
            local bP = rawget(bO, 'Viewmodel')

            if bO.Player == _ and (not bO.Character and (not bO.IsDestroyed and (type(bP) == 'table' and (not bP.IsDestroyed and type(bP.construct) == 'function')))) then
                local bQ, bR = bO.Name, bO.Skin

                if aC.skins then
                    if aC.knife and (aC.knifeSkin and bF[bO.Name]) then
                        bQ, bR = aC.knife, aC.knifeSkin
                    else
                        bR = bD[bO.Name] or bO.Skin
                    end
                end

                bP.Weapon, bP.CameraModelWeapon, bP.Skin = bQ, bQ, bR

                pcall(bP.construct, bP, bK, bO)

                if bP.IsEquipped then
                    pcall(bP.equip, bP, true)
                end
            end
        end

        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end
    end

    bI = function()
        if bJ then
            return
        end

        bJ = true

        task.defer(E)
    end
end

local bJ = ad:Section{
    Title = '皮肤美化',
    Icon = 'palette',
    Opened = false,
}
local bK = bJ:Tab{
    Title = '设置',
    Icon = 'settings',
}

ak.shapeTab(bK, 'Skins')
bK:Section{
    Title = '皮肤更换器',
}
bK:Toggle{
    Title = '皮肤更换器',
    Value = false,
    Flag = 'skinsEnabled',
    Callback = function(bL)
        aC.skins = bL

        bI()
    end,
}
bK:Slider{
    Title = '磨损值（0–100）',
    Value = {
        Min = 0,
        Max = 100,
        Default = 0,
    },
    Flag = 'skinFloat',
    Callback = function(bL)
        aC.float = math.max(bL / 100, 0.001)

        bI()
    end,
}
bK:Toggle{
    Title = '击杀计数（StatTrak）',
    Value = true,
    Flag = 'skinStatTrak',
    Callback = function(bL)
        aC.statTrak = bL

        bI()
    end,
}
bK:Input{
    Title = '击杀计数数值',
    Value = tostring(aC.statTrakCount),
    Placeholder = '1337',
    Flag = 'skinStatTrakCount',
    Callback = function(bL)
        local bM = tonumber(bL)

        if bM then
            aC.statTrakCount = math.floor(bM)

            bI()
        end
    end,
}
bK:Section{
    Title = '手套',
}

do
    local bL = {
        'CT Glove',
        'T Glove',
        'Sports Gloves',
        'Operator Gloves',
        'Driver Gloves',
        'Hand Wraps',
    }

    local function I(bM)
        local bN, bO = {}, L.Assets:FindFirstChild'Skins'
        local bP = bO and (bM and bO:FindFirstChild(bM))

        if bP then
            for bQ, bR in ipairs(bP:GetChildren())do
                bN[#bN + 1] = bR.Name
            end
        end

        table.sort(bN)

        if #bN == 0 then
            bN[1] = 'Stock'
        end

        return bN
    end

    local bM, bN = nil, {
        'Default',
    }

    for bO, bP in ipairs(bL)do
        bN[#bN + 1] = bP
    end

    bK:Dropdown{
        Title = '手套类型',
        Values = bN,
        Value = 'Default',
        Flag = 'gloveType',
        Callback = function(bO)
            bO = type(bO) == 'table' and bO[1] or bO
            aC.glove = bO ~= 'Default' and bO or nil

            local bP = I(aC.glove)

            if not table.find(bP, aC.gloveSkin) then
                aC.gloveSkin = aC.glove and bP[1] or nil
            end
            if bM then
                pcall(function()
                    bM:Refresh(bP)
                end)

                if aC.gloveSkin then
                    pcall(function()
                        bM:Select(aC.gloveSkin)
                    end)
                end
            end

            bI()
        end,
    }

    bM = bK:Dropdown{
        Title = '手套皮肤',
        Values = I(nil),
        Value = 'Stock',
        Flag = 'gloveSkin',
        Callback = function(bO)
            bO = type(bO) == 'table' and bO[1] or bO

            if type(bO) == 'string' and (aC.glove and (table.find(I(aC.glove), bO) and bO ~= aC.gloveSkin)) then
                aC.gloveSkin = bO

                bI()
            end
        end,
    }
end

local bL

bK:Button{
    Title = '清除所有皮肤',
    Callback = function()
        bD = {}
        aC.knife, aC.knifeSkin = nil, nil

        UU()

        if bL then
            bL()
        end

        bI()
    end,
}

local bM, bN = 84, 6

local function LU(bO)
    local bP = bO.UIElements and bO.UIElements.ContainerFrame

    if not bP and type(bO.GetGridPage) == 'function' then
        bP = bO:GetGridPage()
    end
    if not bP then
        return nil
    end

    local bQ = bP:FindFirstChildOfClass'UIListLayout'

    if bQ then
        bQ:Destroy()
    end
    if not bP:FindFirstChildOfClass'UIGridLayout' then
        local bR = Instance.new'UIGridLayout'

        bR.CellSize = UDim2.fromOffset(bM, bM)
        bR.CellPadding = UDim2.fromOffset(bN, bN)
        bR.SortOrder = Enum.SortOrder.LayoutOrder
        bR.HorizontalAlignment = Enum.HorizontalAlignment.Left
        bR.Parent = bP
    end

    return bP
end

local bO = {}

local function Ec(bP)
    if bF[bP.weapon] then
        return aC.knife == bP.weapon and aC.knifeSkin == bP.skin
    end

    return bD[bP.weapon] == bP.skin
end

bL = function()
    for bP, bQ in ipairs(bO)do
        bQ.stroke.Enabled = Ec(bQ.entry)
    end
end

local function Ic(bP, bQ, bR)
    local bS = Instance.new'ImageButton'

    bS.Name = bQ.weapon .. (' | ' .. bQ.skin)
    bS.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
    bS.BackgroundTransparency = 0.6
    bS.BorderSizePixel = 0
    bS.Image = bQ.image
    bS.ScaleType = Enum.ScaleType.Fit
    bS.AutoButtonColor = false
    bS.LayoutOrder = bR
    bS.Parent = bP;
    (Instance.new('UICorner', bS)).CornerRadius = UDim.new(0, 6)

    local bU = Instance.new'UIStroke'

    bU.Color = Color3.fromRGB(255, 255, 255)
    bU.Thickness = 2
    bU.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    bU.Enabled = false
    bU.Parent = bS

    local bV = Instance.new'TextLabel'

    bV.Position = UDim2.fromOffset(2, 2)
    bV.Size = UDim2.new(1, -4, 0, 12)
    bV.BackgroundTransparency = 1
    bV.Font = Enum.Font.GothamBold
    bV.TextSize = 9
    bV.TextColor3 = Color3.fromRGB(200, 200, 200)
    bV.TextXAlignment = Enum.TextXAlignment.Left
    bV.TextTruncate = Enum.TextTruncate.AtEnd
    bV.Text = bQ.weapon
    bV.Parent = bS

    local bW = Instance.new'TextLabel'

    bW.AnchorPoint = Vector2.new(0.5, 1)
    bW.Position = UDim2.new(0.5, 0, 1, -2)
    bW.Size = UDim2.new(1, -4, 0, 14)
    bW.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
    bW.BackgroundTransparency = 0.35
    bW.BorderSizePixel = 0
    bW.Font = Enum.Font.GothamMedium
    bW.TextSize = 10
    bW.TextColor3 = Color3.fromRGB(240, 240, 240)
    bW.TextTruncate = Enum.TextTruncate.AtEnd
    bW.Text = bQ.skin
    bW.Parent = bS;
    (Instance.new('UICorner', bW)).CornerRadius = UDim.new(0, 4)

    aa.connect(bS.MouseButton1Click, function()
        if bF[bQ.weapon] then
            if Ec(bQ) then
                aC.knife, aC.knifeSkin = nil, nil
            else
                aC.knife, aC.knifeSkin = bQ.weapon, bQ.skin
            end
        else
            bD[bQ.weapon] = bD[bQ.weapon] ~= bQ.skin and bQ.skin or nil
        end

        UU()
        bL()
        bI()
    end)

    bO[#bO + 1] = {
        entry = bQ,
        stroke = bU,
    }
end

local bP, bQ = {
    Rifle = '步枪',
    Pistol = '手枪',
    SMG = '冲锋枪',
    Heavy = '重型',
    Knife = '刀具',
}, {
    Rifle = 'crosshair',
    Pistol = 'target',
    SMG = 'zap',
    Heavy = 'bomb',
    Knife = 'sword',
}

for bR, bS in ipairs(bG)do
    local bU = bJ:Tab{
        Title = bP[bS],
        Icon = bQ[bS],
    }
    local bV = LU(bU)

    if bV then
        if #bH[bS] == 0 then
            local bW = Instance.new'TextLabel'

            bW.BackgroundTransparency = 1
            bW.Size = UDim2.fromOffset(bM, bM)
            bW.Font = Enum.Font.GothamMedium
            bW.TextSize = 12
            bW.TextColor3 = Color3.fromRGB(160, 160, 160)
            bW.TextWrapped = true
            bW.Text = '暂无\n皮肤'
            bW.Parent = bV
        else
            for bW, bX in ipairs(bH[bS])do
                Ic(bV, bX, bW)
                aa.breathe()
            end
        end
    end
end

bL()

local bR = ad:Tab{
    Title = '杂项',
    Icon = 'settings',
}

bR:Section{
    Title = '名称伪造',
}

do
    local bS, bU, bV, bW = false, '', setmetatable({}, {
        __mode = 'k',
    }), {}

    for bX, bY in ipairs{
        _.Name,
        _.DisplayName,
    }do
        if type(bY) == 'string' and (#bY > 0 and not table.find(bW, bY)) then
            bW[#bW + 1] = bY
        end
    end

    table.sort(bW, function(bX, bY)
        return #bX > #bY
    end)

    local function R(bX, bY, bZ)
        local b_, b0 = {}, 1

        while true do
            local b1, b2 = bX:find(bY, b0, true)

            if not b1 then
                break
            end

            b_[#b_ + 1] = bX:sub(b0, b1 - 1)
            b_[#b_ + 1] = bZ
            b0 = b2 + 1
        end

        b_[#b_ + 1] = bX:sub(b0)

        return table.concat(b_)
    end
    local function l(bX)
        local bY = bX.Text

        if bY == '' then
            return
        end

        local bZ = bV[bX]

        if bZ and bZ.out == bY then
            return
        end

        local b_ = bY

        for b0, b1 in ipairs(bW)do
            if b_:find(b1, 1, true) then
                b_ = R(b_, b1, bU)
            end
        end

        if b_ ~= bY then
            bV[bX] = {
                orig = bY,
                out = b_,
            }
            bX.Text = b_
        end
    end
    local function r()
        for bX, bY in pairs(bV)do
            pcall(function()
                if bX.Text == bY.out then
                    bX.Text = bY.orig
                end
            end)
        end

        table.clear(bV)
    end

    aa.onUnload(r)

    local function y(bX)
        return bX:IsA'TextLabel' or bX:IsA'TextButton' or bX:IsA'TextBox'
    end
    local function P()
        return bS and (bU ~= '' and not aa.unloaded)
    end

    local bX, bY, bZ, b_ = false, setmetatable({}, {
        __mode = 'k',
    }), {}, 1

    local function c(b0)
        if bY[b0] then
            return
        end

        bY[b0] = true

        aa.connect(b0:GetPropertyChangedSignal'Text', function()
            if P() then
                pcall(l, b0)
            end
        end)
    end
    local function C(b0)
        if not bX or not y(b0) then
            return
        end

        c(b0)

        if P() then
            pcall(l, b0)
        end
    end

    local b0 = _:FindFirstChildOfClass'PlayerGui'

    if b0 then
        aa.connect(b0.DescendantAdded, C)
    end

    pcall(function()
        aa.connect((game:GetService'CoreGui').DescendantAdded, C)
    end)

    local function b()
        bX = true
        bZ, b_ = {}, 1

        local function d(b1)
            if not b1 then
                return
            end

            for b2, b3 in ipairs(b1:GetDescendants())do
                if y(b3) then
                    bZ[#bZ + 1] = b3
                end
            end
        end

        d(b0)

        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end

        pcall(function()
            d(game:GetService'CoreGui')
        end)
    end

    aa.connect(O.Heartbeat, function()
        if b_ > #bZ then
            return
        end
        if setthreadidentity then
            pcall(setthreadidentity, 8)
        end

        local b1 = math.min(b_ + 199, #bZ)

        for b2 = b_, b1, 1 do
            local b3 = bZ[b2]

            if b3.Parent then
                pcall(c, b3)

                if P() then
                    pcall(l, b3)
                end
            end
        end

        b_ = b1 + 1

        if b_ > #bZ then
            bZ, b_ = {}, 1
        end
    end)
    bR:Toggle{
        Title = '名称伪造',
        Value = false,
        Flag = 'nameSpoof',
        Callback = function(b1)
            bS = b1

            if b1 then
                b()
            else
                r()
            end
        end,
    }
    bR:Input{
        Title = '假名称',
        Value = '',
        Placeholder = '任意文本',
        Flag = 'nameSpoofText',
        Callback = function(b1)
            b1 = tostring(b1 or '')

            if b1 == bU then
                return
            end

            r()

            bU = b1

            if bS and bU ~= '' then
                b()
            end
        end,
    }
end

bR:Section{
    Title = '外观',
}

local bS = {}

for bU in pairs(ac:GetThemes())do
    table.insert(bS, bU)
end

table.sort(bS)

do
    local bU, bV = bR:Dropdown{
        Title = '主题',
        Values = {
            ac:GetCurrentTheme(),
        },
        Value = ac:GetCurrentTheme(),
        SearchBarEnabled = true,
        Flag = 'theme',
        Callback = function(bU)
            if type(bU) == 'table' then
                bU = bU[1]
            end
            if bU == ac:GetCurrentTheme() then
                return
            end

            pcall(function()
                ac:SetTheme(bU)
            end)
        end,
    }, false
    local bW = bU and bU.ElementFrame

    if bW then
        aa.connect(bW.MouseEnter, function()
            if bV then
                return
            end

            bV = true

            if setthreadidentity then
                pcall(setthreadidentity, 8)
            end

            local bX = ac:GetCurrentTheme()

            pcall(function()
                bU:Refresh(bS)
            end)
            pcall(function()
                bU:Select(bX)
            end)
        end)
    end
end

bR:Section{
    Title = '配置',
}

local bU = ag

bR:Input{
    Title = '配置名称',
    Value = ag,
    Placeholder = '我的配置',
    Callback = function(bV)
        bU = bV
    end,
}

local bV

bR:Button{
    Title = '保存配置',
    Callback = function()
        local bW = ai and ai(bU)

        if bV then
            pcall(function()
                bV:Refresh(K())
            end)
        end

        ac:Notify{
            Title = bW and '配置已保存' or '保存失败',
            Content = bW and "已保存 '" .. (tostring(bU) .. "'") or '无法保存。',
            Duration = 3,
        }
    end,
}

local bW = ag

bV = bR:Dropdown{
    Title = '配置列表',
    Values = K(),
    Value = ag,
    Callback = function(bX)
        bW = type(bX) == 'table' and bX[1] or bX
    end,
}

bR:Button{
    Title = '加载配置',
    Callback = function()
        local bX = ah and ah(bW)

        ac:Notify{
            Title = bX and '配置已加载' or '加载失败',
            Content = bX and "已加载 '" .. (tostring(bW) .. "'") or '无法加载。',
            Duration = 3,
        }
    end,
}
bR:Button{
    Title = '刷新列表',
    Callback = function()
        if bV then
            pcall(function()
                bV:Refresh(K())
            end)
        end
    end,
}
bR:Button{
    Title = '删除选中',
    Callback = function()
        local bX = aj and aj(bW)

        if bV then
            pcall(function()
                bV:Refresh(K())
            end)
        end

        ac:Notify{
            Title = bX and '配置已删除' or '删除失败',
            Content = tostring(bW),
            Duration = 3,
        }
    end,
}
bR:Button{
    Title = '复制配置字符串',
    Callback = function()
        local bX, bY = pcall(function()
            return aa.cfgCode.export()
        end)

        if bX and bY then
            pcall(function()
                (setclipboard or toclipboard)(bY)
            end)
        end

        ac:Notify{
            Title = bX and (bY and '配置已复制') or '复制失败',
            Content = bX and (bY and #bY .. ' 个字符已复制到剪贴板') or '无法生成字符串',
            Duration = 3,
        }
    end,
}

do
    local bX

    bR:Input{
        Title = '粘贴配置字符串',
        Placeholder = '在此 Ctrl+V',
        Callback = function(bY)
            bY = (tostring(bY or '')):gsub('%s', '')

            if bY == '' or bY == bX then
                return
            end

            bX = bY

            local bZ, b_ = pcall(function()
                return aa.cfgCode.import(bY)
            end)

            ac:Notify{
                Title = bZ and (b_ and '配置已加载') or '加载失败',
                Content = bZ and (b_ and '已应用 ' .. (b_ .. ' 项更改')) or '不是有效的配置字符串',
                Duration = 3,
            }
        end,
    }
end

bR:Section{
    Title = '窗口',
}
bR:Keybind{
    Title = '显示/隐藏界面',
    Value = 'K',
    Flag = 'toggleKey',
    Callback = function(bX)
        pcall(function()
            ad:SetToggleKey(Enum.KeyCode[bX])
        end)
    end,
}
bR:Section{
    Title = '界面显示',
}
bR:Toggle{
    Title = '按键列表',
    Value = false,
    Flag = 'showKeybindList',
    Callback = function(bX)
        ab = bX
    end,
}

bR:Section{
    Title = '击杀提示',
}

bR:Toggle{
    Title = '击杀提示',
    Value = aC.hitLogs ~= false,
    Flag = 'hitLogs',
    Desc = '左上角滚动显示命中 / 击杀日志（Prison Life 同款）',
    Callback = function(bX)
        aC.hitLogs = bX
    end,
}
bR:Toggle{
    Title = '仅我的击杀',
    Value = aC.hitLogOnlyLocal == true,
    Flag = 'hitLogOnlyLocal',
    Desc = '只显示与你相关的击杀与命中',
    Callback = function(bX)
        aC.hitLogOnlyLocal = bX
    end,
}
bR:Toggle{
    Title = '命中播报',
    Value = aC.hitLogShowHits ~= false,
    Flag = 'hitLogShowHits',
    Desc = '命中敌人但没击杀时也推送一条，显示本次伤害与剩余血量',
    Callback = function(bX)
        aC.hitLogShowHits = bX
    end,
}
bR:Slider{
    Title = '命中信息字号',
    Value = {
        Min = 9,
        Max = 26,
        Default = aC.hitLogTextSize or 14,
    },
    Flag = 'hitLogTextSize',
    Callback = function(bX)
        aC.hitLogTextSize = bX

        if a_.feed then
            a_.feed.applyOptions()
        end
    end,
}
bR:Slider{
    Title = '命中信息行距',
    Value = {
        Min = 0,
        Max = 14,
        Default = aC.hitLogLineGap or 1,
    },
    Flag = 'hitLogLineGap',
    Callback = function(bX)
        aC.hitLogLineGap = bX

        if a_.feed then
            a_.feed.applyOptions()
        end
    end,
}
bR:Slider{
    Title = '最大显示数',
    Value = {
        Min = 2,
        Max = 10,
        Default = aC.hitLogMax or 5,
    },
    Flag = 'hitLogMax',
    Callback = function(bX)
        aC.hitLogMax = bX
    end,
}
bR:Slider{
    Title = '持续时间（秒）',
    Value = {
        Min = 2,
        Max = 12,
        Default = aC.hitLogDuration or 5,
    },
    Flag = 'hitLogDuration',
    Callback = function(bX)
        aC.hitLogDuration = bX
    end,
}
bR:Slider{
    Title = '界面缩放',
    Value = {
        Min = 0.5,
        Max = 1.2,
        Default = aC.hitLogScale or 0.78,
    },
    Flag = 'hitLogScale',
    Callback = function(bX)
        aC.hitLogScale = bX

        if a_.feed then
            a_.feed.applyOptions()
        end
    end,
}
bR:Button{
    Title = '测试击杀提示（预览）',
    Callback = function()
        if a_.feed then
            a_.feed.testKill()
        end
    end,
}
bR:Button{
    Title = '测试命中播报（预览）',
    Callback = function()
        if a_.feed then
            a_.feed.testHit()
        end
    end,
}

------------------------------------------------------------------
-- 功能列表 / 按键绑定
-- Obsidian 标签页里直接列出所有已注册功能：
-- 点「按键」打开绑定弹窗，点「模式」切换开关/按住，点「状态」直接开关。
------------------------------------------------------------------
local bindTab = ad:Tab{
    Title = '功能列表',
    Icon = 'list',
}

do
    local page = bindTab:GetGridPage()

    if page then
        local Creator = ac.Creator

        local function C(key, fallback)
            local ok, color = pcall(function()
                return Creator and Creator:GetThemeProperty(key)
            end)

            if ok and typeof(color) == 'Color3' then
                return color
            end

            return fallback
        end

        local textColor = C('Text', Color3.fromRGB(240, 240, 245))
        local mutedColor = C('Placeholder', Color3.fromRGB(155, 155, 170))
        local accentColor = C('Primary', Color3.fromRGB(125, 85, 255))
        local panelColor = C('ElementBackground', Color3.fromRGB(30, 30, 38))
        local greenColor = Color3.fromRGB(105, 220, 150)
        local redColor = Color3.fromRGB(255, 105, 125)

        local layout = Instance.new'UIListLayout'

        layout.Padding = UDim.new(0, 6)
        layout.SortOrder = Enum.SortOrder.LayoutOrder
        layout.Parent = page

        local function Label(parent, text, position, size, align, anchor)
            local label = Instance.new'TextLabel'

            label.BackgroundTransparency = 1
            label.Position = position
            label.Size = size
            label.AnchorPoint = anchor or Vector2.new(0, 0)
            label.Font = Enum.Font.GothamMedium
            label.TextSize = 12
            label.TextColor3 = mutedColor
            label.TextXAlignment = align or Enum.TextXAlignment.Left
            label.Text = text
            label.Parent = parent

            return label
        end

        local hint = Label(page, '点击「按键」绑定或修改，点击「模式」切换开关 / 按住，点击「状态」直接开关功能。', UDim2.fromOffset(8, 0), UDim2.new(1, -16, 0, 28), Enum.TextXAlignment.Left)

        hint.LayoutOrder = 0
        hint.TextWrapped = true

        local header = Instance.new'Frame'

        header.BackgroundTransparency = 1
        header.Size = UDim2.new(1, 0, 0, 20)
        header.LayoutOrder = 1
        header.Parent = page

        Label(header, '功能', UDim2.fromOffset(12, 0), UDim2.new(1, -232, 1, 0), Enum.TextXAlignment.Left)
        Label(header, '按键', UDim2.new(1, -120, 0, 0), UDim2.fromOffset(92, 20), Enum.TextXAlignment.Right, Vector2.new(1, 0))
        Label(header, '模式', UDim2.new(1, -56, 0, 0), UDim2.fromOffset(56, 20), Enum.TextXAlignment.Right, Vector2.new(1, 0))
        Label(header, '状态', UDim2.new(1, -8, 0, 0), UDim2.fromOffset(40, 20), Enum.TextXAlignment.Right, Vector2.new(1, 0))

        local rows = {}

        local function MakeButton(parent, width, right, fill)
            local button = Instance.new'TextButton'

            button.AnchorPoint = Vector2.new(1, 0.5)
            button.Position = UDim2.new(1, -right, 0.5, 0)
            button.Size = UDim2.fromOffset(width, 26)
            button.BackgroundColor3 = fill
            button.BackgroundTransparency = 0.15
            button.BorderSizePixel = 0
            button.AutoButtonColor = false
            button.Font = Enum.Font.GothamMedium
            button.TextSize = 12
            button.TextColor3 = textColor
            button.Text = ''
            button.Parent = parent

            local corner = Instance.new'UICorner'

            corner.CornerRadius = UDim.new(0, 6)
            corner.Parent = button

            local stroke = Instance.new'UIStroke'

            stroke.Color = textColor
            stroke.Transparency = 0.82
            stroke.Thickness = 1
            stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
            stroke.Parent = button

            return button
        end

        local function KeyText(key)
            if not key then
                return '未绑定'
            end
            if key == 'ON' then
                return '始终'
            end

            local map = {
                MouseLeft = '左键',
                MouseRight = '右键',
                MouseMiddle = '中键',
            }

            return map[key] or tostring(key)
        end

        local function ModeText(mode)
            if mode == 'Hold' then
                return '按住'
            end
            if mode == 'Always' then
                return '始终'
            end

            return '开关'
        end

        local function Refresh()
            for _, row in ipairs(rows)do
                local info = ak.get(row.id)

                if info then
                    local bound = info.key ~= nil

                    row.key.Text = KeyText(info.key)
                    row.key.TextColor3 = bound and textColor or mutedColor
                    row.key.BackgroundColor3 = bound and accentColor or panelColor
                    row.key.BackgroundTransparency = bound and 0.15 or 0.35

                    row.mode.Text = ModeText(info.mode)
                    row.mode.TextColor3 = bound and textColor or mutedColor

                    if info.kind == 'toggle' then
                        row.state.Text = info.active and '开启' or '关闭'
                        row.state.TextColor3 = info.active and greenColor or redColor
                        row.state.BackgroundColor3 = info.active and greenColor or panelColor
                        row.state.BackgroundTransparency = 0.82
                    else
                        row.state.Text = '触发'
                        row.state.TextColor3 = textColor
                        row.state.BackgroundColor3 = panelColor
                        row.state.BackgroundTransparency = 0.35
                    end
                end
            end
        end

        for index, entry in ipairs(ak.list())do
            local row = Instance.new'Frame'

            row.Name = 'Feature' .. index
            row.Size = UDim2.new(1, 0, 0, 38)
            row.BackgroundColor3 = panelColor
            row.BackgroundTransparency = 0.72
            row.BorderSizePixel = 0
            row.LayoutOrder = index + 1
            row.Parent = page

            local corner = Instance.new'UICorner'

            corner.CornerRadius = UDim.new(0, 8)
            corner.Parent = row

            local stroke = Instance.new'UIStroke'

            stroke.Color = textColor
            stroke.Transparency = 0.9
            stroke.Thickness = 1
            stroke.Parent = row

            local name = Instance.new'TextLabel'

            name.BackgroundTransparency = 1
            name.Position = UDim2.fromOffset(12, 0)
            name.Size = UDim2.new(1, -232, 1, 0)
            name.Font = Enum.Font.GothamMedium
            name.TextSize = 13
            name.TextColor3 = textColor
            name.TextXAlignment = Enum.TextXAlignment.Left
            name.TextTruncate = Enum.TextTruncate.AtEnd
            name.Text = entry.title
            name.Parent = row

            local key = MakeButton(row, 92, 120, panelColor)
            local mode = MakeButton(row, 56, 56, panelColor)
            local state = MakeButton(row, 40, 8, panelColor)

            aa.connect(key.MouseButton1Click, function()
                ak.edit(entry.id, key)
            end)
            aa.connect(mode.MouseButton1Click, function()
                local info = ak.get(entry.id)

                if info and info.key then
                    ak.setMode(entry.id, info.mode == 'Hold' and 'Toggle' or 'Hold')
                    Refresh()
                else
                    ak.edit(entry.id, mode)
                end
            end)
            aa.connect(state.MouseButton1Click, function()
                ak.toggle(entry.id)
                Refresh()
            end)

            rows[#rows + 1] = {
                id = entry.id,
                key = key,
                mode = mode,
                state = state,
            }
        end

        Refresh()

        task.spawn(function()
            while not aa.unloaded do
                task.wait(0.5)

                if page.Parent then
                    pcall(Refresh)
                end
            end
        end)
    end
end

if ae then
    local bX = ad.ConfigManager

    local function E()
        pcall(function()
            if aF and aF.Default then
                aD = aF.Default
            end
            if aG and aG.Default then
                aE = aG.Default
            end
            if bB and bB.Default then
                bp = bB.Default
            end
            if bC and bC.Default then
                bq = bC.Default
            end
        end)
        pcall(f)
    end
    local function I(bY)
        local bZ = bY.Value

        if type(bZ) == 'table' then
            return tostring(bZ.Default)
        elseif bZ ~= nil then
            return tostring(bZ)
        else
            return tostring(bY.Default)
        end
    end
    local function M()
        local bY = af and af.Elements

        if type(bY) ~= 'table' then
            return nil
        end

        local bZ = {}

        for b_, b0 in next, bY do
            bZ[#bZ + 1] = tostring(b_) .. ('=' .. I(b0))
        end

        table.sort(bZ)

        return table.concat(bZ, ';')
    end

    local bY

    local function x(bZ, b_)
        local b0 = b_.__type

        if b0 == 'Toggle' or b0 == 'Input' or b0 == 'Keybind' then
            return bZ.Value == b_.value
        elseif b0 == 'Slider' then
            return type(bZ.Value) == 'table' and bZ.Value.Default == tonumber(b_.value)
        elseif b0 == 'Colorpicker' then
            return typeof(bZ.Default) == 'Color3' and ((bZ.Default:ToHex()):lower() == (tostring(b_.value)):lower() and (bZ.Transparency or 0) == (b_.transparency or 0))
        elseif b0 == 'Dropdown' then
            local b1, b2 = bZ.Value, b_.value

            if type(b1) == 'table' or type(b2) == 'table' then
                return ar:JSONEncode(b1) == ar:JSONEncode(b2)
            end

            return b1 == b2
        end

        return false
    end
    local function K(bZ)
        local b_ = bZ and bZ.Path

        if not (b_ and (isfile and isfile(b_))) then
            return false
        end

        local b0, b1 = pcall(function()
            return ar:JSONDecode(readfile(b_))
        end)

        if not b0 or type(b1) ~= 'table' then
            return false
        end
        if not b1.__version then
            b1 = {
                __elements = b1,
                __custom = {},
            }
        end

        pcall(function()
            if ad.PendingFlags then
                for b2, b3 in next, ad.PendingFlags do
                    bZ:Register(b2, b3)
                end
            end
        end)

        bZ.CustomData = b1.__custom or {}

        local b2, b3 = bX.Parser, {}

        for b4, b5 in next, b1.__elements or {}do
            local b6 = bZ.Elements[b4]

            if b6 and (type(b5) == 'table' and b2[b5.__type]) then
                local b7, b8 = pcall(x, b6, b5)

                if not (b7 and b8) then
                    b3[#b3 + 1] = {b6, b5}
                end
            end
        end

        local b4 = 1

        while b4 <= #b3 do
            local b5, b6 = os.clock(), 0

            while b4 <= #b3 and (b6 < 8 and os.clock() - b5 < 0.004) do
                local b7 = b3[b4]

                task.spawn(function()
                    pcall(b2[b7[2].__type].Load, b7[1], b7[2])
                end)

                b4, b6 = b4 + 1, b6 + 1
            end

            if b4 <= #b3 and coroutine.isyieldable() then
                task.wait()

                if setthreadidentity then
                    pcall(setthreadidentity, 8)
                end
            end
        end

        return true
    end
    local function c(bZ)
        if bZ and ae.Elements then
            bZ.Elements = ae.Elements
        end
    end

    ai = function(bZ)
        bZ = ((tostring(bZ or '')):gsub('^%s+', '')):gsub('%s+$', '')

        if bZ == '' then
            return false
        end

        local b_ = bX:GetConfig(bZ) or bX:CreateConfig(bZ)

        if not b_ then
            return false
        end

        c(b_)
        pcall(function()
            b_:SetAsCurrent()
        end)

        af, ag = b_, bZ

        if ak and ak.saveBinds then
            ak.saveBinds(false)
        end

        local b0 = pcall(function()
            b_:Save()
        end)

        bY = M()

        return b0
    end
    ah = function(bZ)
        if not bZ or bZ == '' then
            return false
        end

        local b_ = bX:GetConfig(bZ) or bX:CreateConfig(bZ)

        if not b_ then
            return false
        end

        c(b_)
        pcall(function()
            b_:SetAsCurrent()
        end)

        af, ag = b_, bZ

        local b0 = K(b_)

        E()
        pcall(function()
            if ak and ak.loadBinds then
                ak.loadBinds()
            end
        end)

        bY = M()

        return b0
    end
    aj = function(bZ)
        if not bZ or bZ == '' then
            return false
        end

        local b_ = bX:GetConfig(bZ) or bX:CreateConfig(bZ)

        if not b_ or not b_.Delete then
            return false
        end

        local b0 = pcall(function()
            b_:Delete()
        end)

        if bZ == ag then
            af, ag = ae, 'Zamlblox'
        end

        return b0
    end
    aa.cfgCode = (function()
        local bZ, b_, b0, b1, b2, b3, b4, b5 = bX.Parser, 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_', 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmn', 'opqrstuvwxyz0123456789-_', 
[[silentAim,fovRadius,showFov,fovColor,aimPart,wallCheck,teamCheck,noSpread,noRecoil,rage,rageAutoFire,rageAutowall,rageHitbox,rageTargetMode,preferBodyLethal,rageMulti,rageScanHz,minDmg,minDmgOverride,minDmgOverrideValue,aa,aaBase,aaYaw,aaSpin,aaJitter,aaJitterDelay,aaPitch,aaOffShot,autoReload,reloadAt,remoteReload,instaReload,reloadSpeed,esp,espEnemyColor,espColorMode,espTColor,espCTColor,espFade,espVisCheck,espVisColor,espTeam,espTeamColor,espDormant,espDormantTime,espMaxDist,espChams,espChamsMode,espChamsOccluded,espFill,espBox,espBoxStyle,espBoxFill,espHealth,espHealthText,espArmor,espNames,espWeapon,espFlags,espDistance,espTextSize,espSkeleton,espHeadDot,espSnap,espSnapFrom,espArrows,espArrowRadius,espArrowSize,soundEsp,soundEspColor,soundEspBox,soundEspLife,thirdPerson,tpDistance,tpHeight,tpShoulder,tpCollide,tpHeadRot,tpHeadFollow,grenadeRadius_,fovChanger,fovSlider,noScopeZoom,noScopeBorders,scopeStyle,scopeColor,scopeLen,scopeGap,scopeThick,noShake,antiFlash,vmChanger,vmChams,vmChamsMaterial,vmChamsColor,vmChamsTransp,charChanger,charChangerTarget,charChangerModel,charChangerFile,charChangerUser,hitMarker,hitMarkerColor,hitMarkerKill,hitMarkerWhere,hitMarkerAnim,hitMarkerTime,hitMarkerShape,hitMarkerSize,hitMarkerThick,hitMarkerGap,hitMarkerOutline,hitMarkerKillScale,hitMarkerDamage,hitMarkerRise,tracerEnabled,tracerColor,tracerWidth,tracerLife,tracerStyle,tracerFrom,tracerRainbow,tracerOnlyHits,impactEnabled,impactSize,impactGlow,impactColor,hitSound,hitSoundId,hitVol,killSound,killSoundId,killVol,bhop,strafe,strafeMode,strafeFastTurn,strafeAlign,wrl_ambient,wrl_ambientColor,wrl_outdoorColor,wrl_shadows,wrl_forcetime,wrl_time,wrl_saturation,wrl_satvalue,wrl_skybox,wrl_skyboxtype,wrl_skyboxid,wrl_fullbright,wrl_bright,wrl_brightness,wrl_exposure,wrl_night,wrl_nightStrength,wrl_fog,wrl_fogColor,wrl_fogStart,wrl_fogEnd,wrl_noPost,wrl_grade,wrl_contrast,wrl_gradeBright,wrl_gradeTint,wrl_bloom,wrl_bloomIntensity,wrl_bloomSize,wrl_bloomThreshold,wrl_asus,wrl_asusValue,wrl_tint,wrl_tintColor,wrl_tintStrength,wrl_weather,wrl_weatherAmount,wrl_drops,wrl_dropColor,wrl_dropDist,wrl_bomb,skinsEnabled,skinFloat,skinStatTrak,skinStatTrakCount,gloveType,gloveSkin,nameSpoof,nameSpoofText,theme,toggleKey,showKeybindList,hitLogs,charChangerId,charChangerHat,charChangerHatScale]], {
            Hold = 'h',
            Toggle = 't',
            Always = 'a',
        }, {
            h = 'Hold',
            t = 'Toggle',
            a = 'Always',
        }, 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

        local function v(b6)
            local b7 = {}

            for b8 = 1, #b6, 3 do
                local b9, ca, cb = b6:byte(b8, b8 + 2)
                local cc = (b9 * 65536 + (ca or 0) * 256) + (cb or 0)
                local cd = {
                    math.floor(cc / 262144) % 64,
                    math.floor(cc / 4096) % 64,
                    math.floor(cc / 64) % 64,
                    cc % 64,
                }

                b7[#b7 + 1] = b5:sub(cd[1] + 1, cd[1] + 1) .. (b5:sub(cd[2] + 1, cd[2] + 1) .. ((ca and b5:sub(cd[3] + 1, cd[3] + 1) or '=') .. (cb and b5:sub(cd[4] + 1, cd[4] + 1) or '=')))
            end

            return table.concat(b7)
        end
        local function K(b6)
            b6 = b6:gsub('[^%w%+/]', '')

            local b7, b8, b9 = {}, 0, 0

            for ca = 1, #b6, 1 do
                local cb = b5:find(b6:sub(ca, ca), 1, true) - 1

                b8, b9 = b8 * 64 + cb, b9 + 6

                if b9 >= 8 then
                    b9 = b9 - 8

                    local cc = math.floor(b8 / 2 ^ b9)

                    b7[#b7 + 1] = string.char(cc)
                    b8 = b8 - cc * 2 ^ b9
                end
            end

            return table.concat(b7)
        end
        local function c(b6)
            return (tostring(b6)):gsub('[%%,;|~!=%s]', function(b7)
                return string.format('%%%02X', b7:byte())
            end)
        end
        local function C(b6)
            return b6:gsub('%%(%x%x)', function(b7)
                return string.char(tonumber(b7, 16))
            end)
        end
        local function Q(b6)
            b6 = tonumber(b6) or 0

            if b6 == math.floor(b6) and math.abs(b6) < 1000000000 then
                return tostring(math.floor(b6))
            end

            local b7 = ((string.format('%.4f', b6)):gsub('0+$', '')):gsub('^(%-?)0%.', '%1.')

            return b7
        end
        local function b(b6)
            local b7, b8 = b6.__type, b6.value

            if b7 == 'Toggle' then
                return b8 and '1' or '0'
            end
            if b7 == 'Slider' then
                return Q(b8)
            end
            if b7 == 'Colorpicker' then
                local b9 = tonumber(b6.transparency) or 0

                return (tostring(b8)):lower() .. (b9 ~= 0 and '~' .. Q(b9) or '')
            end
            if b7 == 'Dropdown' and type(b8) == 'table' then
                local b9 = {}

                for ca, cb in ipairs(b8)do
                    b9[ca] = c(cb)
                end

                return '|' .. table.concat(b9, '|')
            end

            return c(b8 == nil and '' or b8)
        end
        local function a(b6, b7)
            if b6 == 'Toggle' then
                return {
                    __type = b6,
                    value = b7 == '1',
                }
            end
            if b6 == 'Slider' then
                return {
                    __type = b6,
                    value = tonumber(b7) or 0,
                }
            end
            if b6 == 'Colorpicker' then
                local b8, b9 = b7:match'^([^~]*)~?(.*)$'

                return {
                    __type = b6,
                    value = b8,
                    transparency = tonumber(b9),
                }
            end
            if b6 == 'Dropdown' and b7:sub(1, 1) == '|' then
                local b8 = {}

                for b9 in (b7:sub(2)):gmatch'[^|]+'do
                    b8[#b8 + 1] = C(b9)
                end

                return {
                    __type = b6,
                    value = b8,
                }
            end

            return {
                __type = b6,
                value = C(b7),
            }
        end
        local function T(b6)
            local b7 = bZ[b6.__type]

            if not b7 then
                return nil
            end

            local b8, b9 = pcall(b7.Save, b6)

            return b8 and (type(b9) == 'table' and b(b9)) or nil
        end

        local b6, b7 = {}, {}

        do
            local b8 = 0

            for b9 in b2:gmatch'[^,]+'do
                local ca

                if b8 < #b0 then
                    ca = b0:sub(b8 + 1, b8 + 1)
                else
                    local cb = b8 - #b0
                    local cc = math.floor(cb / 64)

                    if cc < #b1 then
                        ca = b1:sub(cc + 1, cc + 1) .. b_:sub(cb % 64 + 1, cb % 64 + 1)
                    end
                end
                if ca then
                    b6[b9], b7[ca] = ca, b9
                end

                b8 = b8 + 1
            end
        end

        local function Z()
            local b8 = {}

            for b9 in next, ae.Elements do
                b8[b9] = b6[b9] or '!' .. (c(b9) .. '=')
            end

            return b8, b7
        end
        local function o(b8, b9)
            if b8:sub(1, 1) == '!' then
                local ca = b8:find('=', 2, true)

                if not ca then
                    return nil
                end

                return C(b8:sub(2, ca - 1)), b8:sub(ca + 1)
            end

            local ca = b0:find(b8:sub(1, 1), 1, true) and 1 or 2

            return b9[b8:sub(1, ca)], b8:sub(ca + 1)
        end

        local b8 = {}

        pcall(function()
            if ad.PendingFlags then
                for b9, ca in next, ad.PendingFlags do
                    ae:Register(b9, ca)
                end
            end
        end)

        for b9, ca in next, ae.Elements do
            b8[b9] = T(ca)
        end

        local b9 = {}

        function b9.export()
            local ca, cb = Z(), {}

            for cc, cd in next, ae.Elements do
                local ce = b8[cc] and T(cd)

                if ce and ce ~= b8[cc] then
                    cb[#cb + 1] = ca[cc] .. ce
                end
            end

            table.sort(cb)

            local cc = {}

            pcall(function()
                if ak and ak.saveBinds then
                    ak.saveBinds(false)
                end

                local cd = ar:JSONDecode((af or ae):Get'zamlBinds' or '{}')

                for ce, cf in next, cd do
                    if type(cf) == 'table' and cf.key then
                        local cg = ce:match'^auto:(.+)$'
                        local ch = cg and ca[cg]

                        if not ch or ch:sub(1, 1) == '!' then
                            ch = '!' .. (c(ce) .. '=')
                        end

                        cc[#cc + 1] = ch .. ((b3[cf.mode] or 'h') .. c(cf.key))
                    end
                end
            end)
            table.sort(cc)

            return v('z1' .. (table.concat(cb, ',') .. (#cc > 0 and ';' .. table.concat(cc, ',') or '')))
        end
        function b9.import(ca)
            ca = (tostring(ca or '')):gsub('%s', '')

            if ca:sub(1, 2) ~= 'z1' then
                ca = K(ca)
            end
            if ca:sub(1, 2) ~= 'z1' then
                return nil
            end

            local cb, cc = (ca:sub(3)):match'^([^;]*);?(.*)$'
            local cd, ce = Z()
            local cf = {}

            for cg in cb:gmatch'[^,]+'do
                local ch, ci = o(cg, ce)

                if ch then
                    cf[ch] = ci
                end
            end

            local cg = {}

            for ch, ci in next, ae.Elements do
                local cj = cf[ch] or b8[ch]

                if cj and (bZ[ci.__type] and T(ci) ~= cj) then
                    cg[#cg + 1] = {
                        ci,
                        a(ci.__type, cj),
                    }
                end
            end

            local ch = {}

            for ci in cc:gmatch'[^,]+'do
                local cj, ck = o(ci, ce)

                if cj and ci:sub(1, 1) ~= '!' then
                    cj = 'auto:' .. cj
                end
                if cj and #ck >= 2 then
                    ch[cj] = {
                        key = C(ck:sub(2)),
                        mode = b4[ck:sub(1, 1)] or 'Hold',
                    }
                end
            end

            local ci = 1

            while ci <= #cg do
                local cj, ck = os.clock(), 0

                while ci <= #cg and (ck < 8 and os.clock() - cj < 0.004) do
                    local cl = cg[ci]

                    task.spawn(function()
                        pcall(bZ[cl[2].__type].Load, cl[1], cl[2])
                    end)

                    ci, ck = ci + 1, ck + 1
                end

                if ci <= #cg and coroutine.isyieldable() then
                    task.wait()

                    if setthreadidentity then
                        pcall(setthreadidentity, 8)
                    end
                end
            end

            pcall(function()
                local cj = af or ae

                cj:Set('zamlBinds', ar:JSONEncode(ch))

                if ak and ak.loadBinds then
                    ak.loadBinds()
                end
            end)
            E()

            return #cg
        end

        return b9
    end)()
    aa.building = false

    K(ae)
    E()
    pcall(function()
        if ak and ak.loadBinds then
            ak.loadBinds()
        end
    end)
end

task.spawn(function()
    task.wait(1)

    if aa.unloaded then
        return
    end
    if setthreadidentity then
        pcall(setthreadidentity, 8)
    end

    local bX = '1125176583'

    pcall(function()
        ad:Dialog{
            Title = '加入我们的 QQ群',
            Content = '1125176583',
            Buttons = {
                {
                    Title = '点击复制',
                    Variant = 'Primary',
                    Callback = function()
                        pcall(function()
                            (setclipboard or toclipboard)(bX)
                        end)
                        pcall(function()
                            ac:Notify{
                                Title = 'QQ',
                                Content = '复制成功',
                                Duration = 3,
                            }
                        end)
                    end,
                },
                {
                    Title = '关闭',
                    Variant = 'Secondary',
                    Callback = function() end,
                },
            },
        }
    end)
end)

-- ===== ZB 合并模块：卸载清理 =====
pcall(function()
	if type(aa) == 'table' and type(aa.onUnload) == 'function' then
		aa.onUnload(function()
			pcall(function() if _G.ScopeEffect then _G.ScopeEffect.Cleanup() end end)
			pcall(function() if _G.ActiveFeatures then _G.ActiveFeatures.Cleanup() end end)
			pcall(function() if _G.DynamicIsland then _G.DynamicIsland.Destroy() end end)
			pcall(function() if _G.HitEffect then _G.HitEffect.Cleanup() end end)
		end)
	end
end)
