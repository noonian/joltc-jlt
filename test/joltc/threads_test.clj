(ns joltc.threads-test
  "Characters move on several threads at once, one physics system to each.

  joltc gives every character's move its one temp allocator, so this
  holds only while native/build.sh makes that allocator malloc. With
  joltc's default, a stack, Jolt Physics aborts the process (\"TempAllocator:
  Freeing in the wrong order\") or a move comes out wrong."
  (:require [clojure.test :refer [deftest is]]
            [jolt.ffi :as ffi]
            [joltc.shim :as shim]
            [joltc.ffi :as j]))

(def ^:private threads 8)
(def ^:private moves 5000)

(defn- vec3 [arena x y z]
  (doto (ffi/alloc arena j/JPH_Vec3) (ffi/write j/JPH_Vec3 {:x x :y y :z z})))

(defn- create-system
  "A system holding a floor and one character standing on it."
  [arena]
  (let [upright (doto (ffi/alloc arena j/JPH_Quat) (ffi/write j/JPH_Quat {:x 0.0 :y 0.0 :z 0.0 :w 1.0}))
        bpl (j/JPH_BroadPhaseLayerInterfaceTable_Create 2 2)
        _ (j/JPH_BroadPhaseLayerInterfaceTable_MapObjectToBroadPhaseLayer bpl 0 0)
        _ (j/JPH_BroadPhaseLayerInterfaceTable_MapObjectToBroadPhaseLayer bpl 1 1)
        pairs (j/JPH_ObjectLayerPairFilterTable_Create 2)
        _ (j/JPH_ObjectLayerPairFilterTable_EnableCollision pairs 0 1)
        ovb (j/JPH_ObjectVsBroadPhaseLayerFilterTable_Create bpl 2 pairs 2)
        system (j/JPH_PhysicsSystem_Create
                (doto (ffi/alloc arena j/JPH_PhysicsSystemSettings)
                  (ffi/write j/JPH_PhysicsSystemSettings
                             {:maxBodies 16 :numBodyMutexes 0 :maxBodyPairs 64
                              :maxContactConstraints 64 :_padding 0
                              :broadPhaseLayerInterface bpl :objectLayerPairFilter pairs
                              :objectVsBroadPhaseLayerFilter ovb})))
        floor (j/JPH_BodyCreationSettings_Create3 (j/JPH_BoxShape_Create (vec3 arena 500.0 0.5 500.0) 0.05)
                                                  (vec3 arena 0.0 -0.5 0.0) upright j/JPH_MotionType_Static 0)
        _ (j/JPH_BodyInterface_CreateAndAddBody (j/JPH_PhysicsSystem_GetBodyInterface system) floor
                                                j/JPH_Activation_DontActivate)
        _ (j/JPH_BodyCreationSettings_Destroy floor)
        settings (ffi/alloc arena j/JPH_CharacterVirtualSettings)
        _ (j/JPH_CharacterVirtualSettings_Init settings)
        _ (ffi/write settings j/JPH_CharacterVirtualSettings
                     (assoc-in (ffi/read settings j/JPH_CharacterVirtualSettings) [:base :shape]
                               (j/JPH_CapsuleShape_Create 0.6 0.3)))
        character (j/JPH_CharacterVirtual_Create settings (vec3 arena 0.0 0.92 0.0) upright 0 system)]
    {:system system :character character}))

(defn- walk
  "Walk the character across the floor, and return where it ends."
  [{:keys [system character]}]
  (with-open [arena (ffi/confined-arena)]
    (let [at (ffi/alloc arena j/JPH_Vec3)
          velocity (vec3 arena 1.0 -1.0 0.3)
          update (doto (ffi/alloc arena j/JPH_ExtendedUpdateSettings)
                   (ffi/write j/JPH_ExtendedUpdateSettings
                              {:stickToFloorStepDown {:x 0.0 :y -0.5 :z 0.0}
                               :walkStairsStepUp {:x 0.0 :y 0.4 :z 0.0}
                               :walkStairsMinStepForward 0.02 :walkStairsStepForwardTest 0.15
                               :walkStairsCosAngleForwardContact 0.26
                               :walkStairsStepDownExtra {:x 0.0 :y 0.0 :z 0.0}}))]
      (dotimes [_ moves]
        (j/JPH_CharacterVirtual_SetLinearVelocity character velocity)
        (j/JPH_CharacterVirtual_RefreshContacts character 1 system 0 0)
        (j/JPH_CharacterVirtual_ExtendedUpdate character (/ 1.0 60.0) update 1 system 0 0))
      (j/JPH_CharacterVirtual_GetPosition character at)
      (ffi/read at j/JPH_Vec3))))

(deftest characters-move-on-several-threads
  (shim/load-libraries!)                       ; throws on a library too old for this, which would abort
  (is (j/JPH_Init))
  (with-open [arena (ffi/confined-arena)]
    ;; made on one thread: joltc's table of systems has no lock
    (let [[alone & together] (mapv (fn [_] (create-system arena)) (range (inc threads)))
          expected (walk alone)
          start (promise)
          ends (mapv (fn [s] (future @start (walk s))) together)]
      (is (< 50.0 (:x expected)) "the character got somewhere")
      (deliver start true)
      (doseq [end ends]
        (is (= expected @end) "each ends where one walking alone does"))
      (doseq [{:keys [system character]} (cons alone together)]
        (j/JPH_CharacterBase_Destroy character)
        (j/JPH_PhysicsSystem_Destroy system)))))
