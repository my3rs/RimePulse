PROJECT := RimePulse.xcodeproj
SCHEME := RimePulse
DESTINATION := platform=macOS,arch=arm64
DERIVED_DATA := /tmp/rimepulse-derived
DEBUG_APP := $(DERIVED_DATA)/Build/Products/Debug/RimePulse.app
RELEASE_APP := $(DERIVED_DATA)/Build/Products/Release/RimePulse.app
CORE_PKG := Packages/RimePulseCore
LOCAL_XCCONFIG := Local.xcconfig
SIGN_ARGS := $(if $(wildcard $(LOCAL_XCCONFIG)),-xcconfig $(LOCAL_XCCONFIG),CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="")

.PHONY: help build release run test install clean

help: ## 显示可用命令
	@echo "RimePulse 常用命令："
	@echo "  make build    - 编译 Debug 版本"
	@echo "  make run      - 编译并启动 Debug 版本"
	@echo "  make test     - 运行 RimePulseCore 全部单元测试"
	@echo "  make release  - 编译 Release 版本"
	@echo "  make install  - 编译 Release 并安装到 /Applications/RimePulse.app"
	@echo "  make clean    - 清理 /tmp 构建缓存"

build: ## 编译 Debug 版本
	@echo "正在编译 $(SCHEME) (Debug)..."
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination "$(DESTINATION)" -configuration Debug -derivedDataPath $(DERIVED_DATA) $(SIGN_ARGS) -allowProvisioningUpdates -quiet build
	@echo "编译完成：$(DEBUG_APP)"

release: ## 编译 Release 版本
	@echo "正在编译 $(SCHEME) (Release)..."
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination "$(DESTINATION)" -configuration Release -derivedDataPath $(DERIVED_DATA) $(SIGN_ARGS) -allowProvisioningUpdates -quiet build
	@echo "编译完成：$(RELEASE_APP)"

run: build ## 编译并启动 Debug 版本
	@-pkill -x RimePulse 2>/dev/null || true
	@open "$(DEBUG_APP)"

test: ## 运行核心领域层单元测试
	@CLANG_MODULE_CACHE_PATH=/tmp/rimepulse-clang-cache \
	swift test --package-path $(CORE_PKG) --scratch-path /tmp/rimepulse-build --disable-sandbox

install: release ## 编译 Release 并安装到 /Applications
	@-pkill -x RimePulse 2>/dev/null || true
	@rm -rf /Applications/RimePulse.app
	@cp -R "$(RELEASE_APP)" /Applications/RimePulse.app
	@echo "已安装到 /Applications/RimePulse.app"
	@open /Applications/RimePulse.app

clean: ## 清理临时构建产物
	@rm -rf $(DERIVED_DATA) /tmp/rimepulse-build /tmp/rimepulse-clang-cache
