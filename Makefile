# Thin wrapper around build.sh. All logic is in build.sh.
# Give settings on the command line, for example:
#   make build ENGINE=podman KVER=5.14.0-741.35.1.el9_9.x86_64
FLAGS :=
ifneq ($(strip $(ENGINE)),)
FLAGS += --engine $(ENGINE)
endif
ifneq ($(strip $(KVER)),)
FLAGS += --kver $(KVER)
endif
ifneq ($(strip $(REF)),)
FLAGS += --ref $(REF)
endif
ifeq ($(strip $(FORCE)),1)
FLAGS += --force
endif

.PHONY: all image source build repo shell env clean distclean help

all:       ; ./build.sh $(FLAGS) all
image:     ; ./build.sh $(FLAGS) image
source:    ; ./build.sh $(FLAGS) source
build:     ; ./build.sh $(FLAGS) build
repo:      ; ./build.sh $(FLAGS) repo
shell:     ; ./build.sh $(FLAGS) shell
env:       ; ./build.sh $(FLAGS) env
clean:     ; ./build.sh clean
distclean: ; ./build.sh distclean
help:      ; ./build.sh --help
