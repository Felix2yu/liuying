# 留影（LiuYing）—— 目标约定见 Felix2yu/.github/docs/makefile.md
# SwiftPM 菜单栏应用 + 分享扩展；无 Dockerfile，docker 目标按 NO_DOCKER 登记豁免。
SWIFT := swift
# -disable-sandbox：@Observable / Observation 宏插件在受限 SwiftPM 沙箱里会失败。
FLAGS := -Xswiftc -disable-sandbox

.PHONY: help build dev test lint lint-strict fmt app clean

help:
	@echo "make build       编译全部 target"
	@echo "make dev         运行菜单栏应用（swift run liuying）"
	@echo "make test        单元测试（LiuYingCoreTests）"
	@echo "make lint        编译期类型检查（swift build）"
	@echo "make lint-strict 追加 xcrun swift-format lint --strict（存量告警未清零）"
	@echo "make fmt         xcrun swift-format format -i 写回"
	@echo "make app         ./build-app.sh 打包 留影.app（含内嵌 liuying-engine）"
	@echo "make clean       swift package clean"

build:
	$(SWIFT) build $(FLAGS)

dev:
	$(SWIFT) run $(FLAGS) liuying

test:
	$(SWIFT) test $(FLAGS)

lint: build

lint-strict: lint
	xcrun swift-format lint -r --strict Sources Tests

fmt:
	xcrun swift-format format -i -r Sources Tests

app:
	./build-app.sh

clean:
	$(SWIFT) package clean
